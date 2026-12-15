import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RullinoCore

final class CoreTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "rullino-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func jpeg(shade: CGFloat = 0.5) -> Data {
        let c = CGContext(data: nil, width: 1440, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(red: shade, green: 0.4, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1440, height: 1080))
        let out = NSMutableData()
        let d = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
        return out as Data
    }

    /// A JPEG with the camera's bad date, wrong size and a MakerNote pointing nowhere.
    func charmera(_ date: String, shade: CGFloat = 0.5) -> Data {
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16) }
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) -> [UInt8] { le16(tag) + le16(type) + le32(count) + le32(value) }
        let make = Array("KODAK\0".utf8), stamp = Array(date.utf8) + [0]
        let exifAt = 8 + 2 + 24 + 4, heap = exifAt + 2 + 48 + 4
        var t: [UInt8] = [0x49, 0x49, 42, 0] + le32(8)
        t += le16(2) + entry(0x010F, 2, make.count, heap) + entry(0x8769, 4, 1, exifAt) + le32(0)
        t += le16(4) + entry(0x9003, 2, stamp.count, heap + 6) + entry(0x927C, 7, 5000, 0xFFFFFF)
        t += entry(0xA002, 4, 1, 640) + entry(0xA003, 4, 1, 480) + le32(0) + make + stamp
        let payload = Array("Exif\0\0".utf8) + t, n = payload.count + 2
        return Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(n >> 8), UInt8(n & 255)] + payload) + jpeg(shade: shade).dropFirst(2)
    }

    func testRepairsDateAndSizeWithoutTouchingImage() throws {
        let broken = charmera("2026:03:03:12:16:29")
        let info = CharmeraEXIF.info(from: broken)
        XCTAssertTrue(info.hasCharmeraDate)
        let fixed = try CharmeraEXIF.repaired(broken, date: XCTUnwrap(info.date))
        let source = CGImageSourceCreateWithData(fixed as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [String: Any]
        let exif = props["{Exif}"] as! [String: Any], tiff = props["{TIFF}"] as! [String: Any]
        XCTAssertEqual(exif["DateTimeOriginal"] as? String, "2026:03:03 12:16:29")
        XCTAssertEqual(exif["PixelXDimension"] as? Int, 1440)
        XCTAssertEqual(exif["PixelYDimension"] as? Int, 1080)
        XCTAssertEqual(tiff["Make"] as? String, "KODAK")
        XCTAssertEqual(fixed.suffix(5000), broken.suffix(5000))
        XCTAssertFalse(CharmeraEXIF.info(from: fixed).hasCharmeraDate)
    }

    /// Some cameras write no EXIF at all: the file's date is all there is.
    func testPhotoWithoutEXIFGetsDateFromFileAndCanBeRedated() async throws {
        let url = dir.appending(path: "PICT0001.jpg"), day = CharmeraEXIF.parseDate("2025:03:09:08:07:06")!
        try jpeg().write(to: url)
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: url.path)
        let file = try MediaFile(url: url)
        XCTAssertEqual(file.date, day)
        let importer = Importer(root: dir.appending(path: "lib"), layout: .day, convertVideos: true)
        let imported = try await importer.importFile(file, date: file.date)
        XCTAssertEqual(CharmeraEXIF.info(from: try Data(contentsOf: imported)).date, day)
        let moved = try await importer.redate(imported, kind: .photo, to: day.addingTimeInterval(86400))
        XCTAssertTrue(moved.path.hasSuffix("2025/2025-03-10/2025-03-10_08-07-06.jpg"))
        XCTAssertEqual(CharmeraEXIF.info(from: try Data(contentsOf: moved)).date, day.addingTimeInterval(86400))
        XCTAssertFalse(FileManager.default.fileExists(atPath: imported.deletingLastPathComponent().path))
    }

    func testCardDeletesOnlyTheExpectedShot() throws {
        let one = dir.appending(path: "PICT0001.jpg"), two = dir.appending(path: "PICT0002.jpg")
        try jpeg(shade: 0.1).write(to: one)
        try jpeg(shade: 0.9).write(to: two)
        let key = try MediaFile(url: one).key
        XCTAssertThrowsError(try CameraCard.delete(two, key: key))
        XCTAssertTrue(FileManager.default.fileExists(atPath: two.path))
        try CameraCard.delete(one, key: key)
        XCTAssertFalse(FileManager.default.fileExists(atPath: one.path))
    }

    func testGarbageIsHandled() {
        XCTAssertNil(CharmeraEXIF.parseDate("0000:00:00:00:00:00"))
        XCTAssertThrowsError(try CharmeraEXIF.repaired(Data([1, 2, 3, 4, 5]), date: .now))
        for cut in stride(from: 0, to: 400, by: 1) { _ = CharmeraEXIF.info(from: charmera("2026:03:03:12:16:29").prefix(cut)) }
        XCTAssertThrowsError(try AVIVideo(data: Data("RIFF\0\0\0\0AVI ....".utf8)))
    }

    func testImportSortsKeepsBothShotsOfASecondAndLeavesSource() async throws {
        let dcim = dir.appending(path: "cam/DCIM/100"); try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)
        try charmera("2026:05:01:10:00:00", shade: 0.1).write(to: dcim.appending(path: "A.JPG"))
        try charmera("2026:03:03:12:16:29", shade: 0.3).write(to: dcim.appending(path: "B.JPG"))
        try charmera("2026:03:03:12:16:29", shade: 0.9).write(to: dcim.appending(path: "C.JPG"))
        try Data("x".utf8).write(to: dcim.appending(path: "._A.JPG"))
        let files = MediaScanner.camera(dir.appending(path: "cam"))
        XCTAssertEqual(files.map(\.url.lastPathComponent), ["B.JPG", "C.JPG", "A.JPG"])
        let before = try Data(contentsOf: files[0].url)
        let importer = Importer(root: dir.appending(path: "lib"), layout: .month, convertVideos: true)
        let one = try await importer.importFile(files[0], date: files[0].date)
        let two = try await importer.importFile(files[1], date: files[1].date)
        XCTAssertTrue(one.path.hasSuffix("lib/2026/2026-03/2026-03-03_12-16-29.jpg"))
        XCTAssertEqual(two.lastPathComponent, "2026-03-03_12-16-29-2.jpg")
        XCTAssertEqual(before, try Data(contentsOf: files[0].url))
        // A hand-made copy of a camera file is recognised as the same shot.
        try FileManager.default.copyItem(at: files[2].url, to: dir.appending(path: "lib/renamed.jpg"))
        let found = MediaScanner.library(dir.appending(path: "lib"), knownPaths: [one.path, two.path], cameraSizes: [files[2].size])
        XCTAssertEqual(found.loose.map(\.key), [files[2].key])
    }

    func testVideoBecomesPlayableMP4() async throws {
        guard let path = ProcessInfo.processInfo.environment["SAMPLE_AVI"] else { throw XCTSkip("SAMPLE_AVI not set") }
        let file = try MediaFile(url: URL(fileURLWithPath: path))
        let out = try await Importer(root: dir, layout: .flat, convertVideos: true).importFile(file, date: file.date)
        XCTAssertEqual(out.pathExtension, "mp4")
        let asset = AVURLAsset(url: out)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 3, accuracy: 0.15)
        let tracks = try await asset.load(.tracks)
        XCTAssertEqual(Set(tracks.map(\.mediaType)), [.video, .audio])
        let day = CharmeraEXIF.parseDate("2026:08:09:10:11:12")!
        let moved = try await Importer(root: dir, layout: .flat, convertVideos: true).redate(out, kind: .video, to: day)
        XCTAssertEqual(moved.lastPathComponent, "2026-08-09_10-11-12.mp4")
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        let stamp = try await AVURLAsset(url: moved).load(.creationDate)?.load(.dateValue)
        XCTAssertEqual(stamp, day)
        let bytes = try Data(contentsOf: moved), at = try XCTUnwrap(bytes.range(of: Data("mvhd".utf8))).upperBound + 4
        XCTAssertEqual(bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }, Int(day.timeIntervalSince1970) + 2_082_844_800)
        XCTAssertNotNil(try AVIVideo(data: Data(contentsOf: file.url).prefix(1_000_000)).firstFrame(maxPixel: 400))
    }

    func testFramesRepeatedOnlyInIndexAreKept() throws {
        func le(_ v: Int) -> Data { Data([UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24 & 255)]) }
        func chunk(_ id: String, _ body: Data) -> Data { Data(id.utf8) + le(body.count) + body }
        let movi = Data("movi".utf8) + chunk("00dc", Data([1, 2, 3, 4])) + chunk("00dc", Data([5, 6, 7, 8]))
        let index = [4, 16, 16].reduce(Data()) { $0 + Data("00dc".utf8) + le(16) + le($1) + le(4) }
        let video = try AVIVideo(data: chunk("RIFF", Data("AVI ".utf8) + chunk("LIST", movi) + chunk("idx1", index)))
        XCTAssertEqual(video.frames.count, 3)
        XCTAssertEqual(video.frames[1], video.frames[2])
    }

    func testStandardHuffmanTablesAreRestored() throws {
        XCTAssertEqual(AVIVideo.huffmanTables.prefix(2), Data([0xFF, 0xC4]))
        let complete = AVIVideo.completeJPEG(Data([0xFF, 0xD8, 0xFF, 0xDA, 0, 2]))
        XCTAssertEqual(complete.count, 6 + AVIVideo.huffmanTables.count)
    }
}
