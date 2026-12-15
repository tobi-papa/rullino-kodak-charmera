import Foundation

/// Reads and repairs the EXIF block written by the Charmera.
///
/// The camera writes dates as `2026:03:03:12:16:29` (the standard wants a space
/// before the time), wrong dimensions and a corrupt MakerNote. The block is
/// rebuilt from its readable tags; the compressed image is never touched.
public enum CharmeraEXIF {
    public struct Info {
        public var date: Date?
        /// True when the date uses the camera's non-standard format.
        public var hasCharmeraDate = false
    }

    public enum Failure: Error { case notJPEG }

    struct Entry {
        var tag: UInt16, type: UInt16, count: UInt32
        var value: [UInt8]
    }

    // MARK: Public API

    /// `data` may be just the beginning of the file.
    public static func info(from data: Data) -> Info {
        let bytes = [UInt8](data)
        guard let tiff = segments(bytes).exif, let parsed = parse(Array(bytes[tiff])) else { return Info() }
        let candidates = [0x9003, 0x9004].compactMap { tag in parsed.exif.first { $0.tag == tag } }
            + parsed.ifd0.filter { $0.tag == 0x0132 }
        for entry in candidates {
            let text = String(decoding: entry.value.prefix { $0 != 0 }, as: UTF8.self)
            if let date = parseDate(text) {
                return Info(date: date, hasCharmeraDate: text.split(separator: ":").count == 6)
            }
        }
        return Info()
    }

    public static func repaired(_ data: Data, date: Date) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { throw Failure.notJPEG }
        let found = segments(bytes)
        let parsed = found.exif.flatMap { parse(Array(bytes[$0])) }
        let big = parsed?.bigEndian ?? false
        var ifd0 = parsed?.ifd0 ?? []
        var exif = parsed?.exif ?? []

        let stamp = Array(format(date).utf8) + [0]
        func set(_ list: inout [Entry], _ entry: Entry) {
            list.removeAll { $0.tag == entry.tag }
            list.append(entry)
        }
        func ascii(_ tag: UInt16) -> Entry { Entry(tag: tag, type: 2, count: UInt32(stamp.count), value: stamp) }
        func long(_ tag: UInt16, _ n: Int) -> Entry { Entry(tag: tag, type: 4, count: 1, value: be32(UInt32(n), big)) }

        // Pointers and blobs whose offsets can't survive a rebuild.
        ifd0.removeAll { [0x8769, 0x8825, 0x0201, 0x0202].contains($0.tag) }
        exif.removeAll { [0x927C, 0xA005].contains($0.tag) }
        set(&ifd0, ascii(0x0132))
        set(&exif, ascii(0x9003))
        set(&exif, ascii(0x9004))
        if let size = found.size {
            set(&exif, long(0xA002, size.width))
            set(&exif, long(0xA003, size.height))
        }

        let tiff = build(ifd0: ifd0, exif: exif, big: big)
        let payload = Array("Exif\0\0".utf8) + tiff
        guard payload.count + 2 <= 0xFFFF else { throw Failure.notJPEG }
        var out = Data([0xFF, 0xD8, 0xFF, 0xE1])
        out.append(contentsOf: be16(UInt16(payload.count + 2), true))
        out.append(contentsOf: payload)
        var cursor = 2
        for range in found.exifSegments {
            out.append(contentsOf: bytes[cursor..<range.lowerBound])
            cursor = range.upperBound
        }
        out.append(contentsOf: bytes[cursor...])
        return out
    }

    /// Accepts any six numbers, whatever separates them.
    static func parseDate(_ text: String) -> Date? {
        let n = text.split { !$0.isASCII || !$0.isNumber }.prefix(6).compactMap { Int($0) }
        guard n.count == 6, n[0] >= 1990, (1...12).contains(n[1]), (1...31).contains(n[2]),
              n[3] < 24, n[4] < 60, n[5] < 61 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(
            year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4], second: n[5]))
    }

    static func format(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d:%02d:%02d %02d:%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    // MARK: JPEG

    private static func segments(_ b: [UInt8]) -> (exif: Range<Int>?, exifSegments: [Range<Int>], size: (width: Int, height: Int)?) {
        var tiff: Range<Int>?, all: [Range<Int>] = [], size: (width: Int, height: Int)?
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return (nil, [], nil) }
        var p = 2
        while p + 4 <= b.count, b[p] == 0xFF {
            let marker = b[p + 1]
            if marker == 0xFF { p += 1; continue }
            if marker == 0xDA || marker == 0xD9 { break }
            let length = Int(b[p + 2]) << 8 | Int(b[p + 3])
            let end = p + 2 + length
            guard length >= 2, end <= b.count else { break }
            if marker == 0xE1, length >= 8, Array(b[(p + 4)..<(p + 8)]) == Array("Exif".utf8) {
                all.append(p..<end)
                if tiff == nil, p + 10 <= end { tiff = (p + 10)..<end }
            }
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker), length >= 7 {
                size = (Int(b[p + 7]) << 8 | Int(b[p + 8]), Int(b[p + 5]) << 8 | Int(b[p + 6]))
            }
            p = end
        }
        return (tiff, all, size)
    }

    // MARK: TIFF

    private static let typeSize: [UInt16: Int] = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8]

    private static func parse(_ t: [UInt8]) -> (bigEndian: Bool, ifd0: [Entry], exif: [Entry])? {
        guard t.count >= 14 else { return nil }
        let big: Bool
        switch (t[0], t[1]) {
        case (0x49, 0x49): big = false
        case (0x4D, 0x4D): big = true
        default: return nil
        }
        func u16(_ o: Int) -> Int { big ? Int(t[o]) << 8 | Int(t[o + 1]) : Int(t[o + 1]) << 8 | Int(t[o]) }
        func u32(_ o: Int) -> Int { big ? u16(o) << 16 | u16(o + 2) : u16(o + 2) << 16 | u16(o) }
        // Entries pointing outside the block are dropped, the rest is kept.
        func directory(_ offset: Int) -> [Entry] {
            guard offset >= 8, offset + 2 <= t.count else { return [] }
            var result: [Entry] = []
            for i in 0..<u16(offset) {
                let e = offset + 2 + i * 12
                guard e + 12 <= t.count else { break }
                let type = UInt16(u16(e + 2)), count = u32(e + 4)
                guard let unit = typeSize[type], count > 0, count <= t.count else { continue }
                let size = unit * count
                let start = size <= 4 ? e + 8 : u32(e + 8)
                guard start + size <= t.count else { continue }
                result.append(Entry(tag: UInt16(u16(e)), type: type, count: UInt32(count), value: Array(t[start..<(start + size)])))
            }
            return result
        }
        let ifd0 = directory(u32(4))
        var exif: [Entry] = []
        if let pointer = ifd0.first(where: { $0.tag == 0x8769 }), pointer.value.count == 4 {
            let v = pointer.value.map(Int.init)
            exif = directory(big ? v[0] << 24 | v[1] << 16 | v[2] << 8 | v[3] : v[3] << 24 | v[2] << 16 | v[1] << 8 | v[0])
        }
        return (big, ifd0, exif)
    }

    private static func build(ifd0: [Entry], exif: [Entry], big: Bool) -> [UInt8] {
        func directory(_ entries: [Entry], at offset: Int) -> [UInt8] {
            let sorted = entries.sorted { $0.tag < $1.tag }
            var table = be16(UInt16(sorted.count), big), heap: [UInt8] = []
            let heapStart = offset + 2 + sorted.count * 12 + 4
            for e in sorted {
                table += be16(e.tag, big) + be16(e.type, big) + be32(e.count, big)
                if e.value.count <= 4 {
                    table += e.value + [UInt8](repeating: 0, count: 4 - e.value.count)
                } else {
                    table += be32(UInt32(heapStart + heap.count), big)
                    heap += e.value
                    if heap.count % 2 == 1 { heap.append(0) }
                }
            }
            return table + [0, 0, 0, 0] + heap
        }
        func withPointer(_ offset: Int) -> [Entry] {
            ifd0 + [Entry(tag: 0x8769, type: 4, count: 1, value: be32(UInt32(offset), big))]
        }
        let exifOffset = 8 + directory(withPointer(0), at: 8).count
        return (big ? [0x4D, 0x4D] : [0x49, 0x49]) + be16(42, big) + be32(8, big)
            + directory(withPointer(exifOffset), at: 8) + directory(exif, at: exifOffset)
    }

    private static func be16(_ v: UInt16, _ big: Bool) -> [UInt8] {
        let b = [UInt8(v >> 8), UInt8(v & 0xFF)]
        return big ? b : b.reversed()
    }

    private static func be32(_ v: UInt32, _ big: Bool) -> [UInt8] {
        let b = [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
        return big ? b : b.reversed()
    }
}
