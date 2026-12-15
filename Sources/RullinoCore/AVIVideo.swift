import AVFoundation
import ImageIO

/// Minimal reader for the camera's AVI files (Motion JPEG + PCM audio) and
/// converter to MP4. AVFoundation opens these files but can't transcode them.
public struct AVIVideo {
    public enum Failure: Error { case notAVI, noFrames, badFrame, writer(Error?) }

    struct Audio { var channels: Int, sampleRate: Int, bits: Int }

    let data: Data
    private(set) var frameDuration = CMTime(value: 1, timescale: 30)
    private(set) var audio: Audio?
    private(set) var frames: [Range<Int>] = []
    private(set) var sound: [Range<Int>] = []
    private var movi: Int?
    private var index: Range<Int>?

    /// Only a prefix of the file is needed to get at the first frame.
    public init(data: Data) throws {
        self.data = data
        guard data.count > 12, fourCC(0) == "RIFF", fourCC(8) == "AVI " else { throw Failure.notAVI }
        var streamType = "", offset = 0
        while offset + 12 <= data.count, fourCC(offset) == "RIFF" {
            let end = offset + 8 + u32(offset + 4)
            walk(offset + 12, min(end, data.count), &streamType)
            offset = end + end % 2
        }
        applyIndex()
        guard !frames.isEmpty else { throw Failure.noFrames }
    }

    /// The camera stores about 20 real frames per second and reaches 30 by
    /// listing some of them twice, in the index only. Reading just the frames
    /// would give a video that runs too fast for its sound.
    private mutating func applyIndex() {
        guard let index, let movi else { return }
        let stored = Dictionary(frames.map { ($0.lowerBound, $0) }, uniquingKeysWith: { a, _ in a })
        var listed: [Range<Int>] = []
        for entry in stride(from: index.lowerBound, to: index.upperBound - 15, by: 16) where fourCC(entry).hasSuffix("dc") {
            // Offsets count from "movi" or from the start of the file.
            let offset = u32(entry + 8) + 8
            guard let frame = stored[movi + offset] ?? stored[offset] else { return }
            listed.append(frame)
        }
        if listed.count > frames.count { frames = listed }
    }

    private func fourCC(_ o: Int) -> String {
        String(decoding: data[(data.startIndex + o)..<(data.startIndex + o + 4)], as: UTF8.self)
    }
    private func u16(_ o: Int) -> Int { Int(data[data.startIndex + o]) | Int(data[data.startIndex + o + 1]) << 8 }
    private func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }

    private mutating func walk(_ start: Int, _ end: Int, _ streamType: inout String) {
        var p = start
        while p + 8 <= end {
            let id = fourCC(p), size = u32(p + 4), body = p + 8
            if id == "LIST" {
                if body + 4 <= end, movi == nil, fourCC(body) == "movi" { movi = body }
                if body + 4 <= end { walk(body + 4, min(body + size, end), &streamType) }
            } else if body + size <= end {
                if id == "idx1" {
                    index = body..<(body + size)
                } else if id == "strh", size >= 28 {
                    streamType = fourCC(body)
                    let scale = u32(body + 20), rate = u32(body + 24)
                    if streamType == "vids", scale > 0, rate > 0, rate / scale <= 240 {
                        frameDuration = CMTime(value: CMTimeValue(scale), timescale: CMTimeScale(clamping: rate))
                    }
                } else if id == "strf", streamType == "auds", size >= 16, u16(body) == 1 {
                    let format = Audio(channels: u16(body + 2), sampleRate: u32(body + 4), bits: u16(body + 14))
                    if [1, 2].contains(format.channels), [8, 16].contains(format.bits), format.sampleRate > 0 { audio = format }
                } else if id.hasSuffix("dc") || id.hasSuffix("db") {
                    // An empty chunk means "repeat the previous frame".
                    if size > 0 { frames.append(body..<(body + size)) }
                    else if let last = frames.last { frames.append(last) }
                } else if id.hasSuffix("wb"), size > 0 {
                    sound.append(body..<(body + size))
                }
            }
            p = body + size + size % 2
        }
    }

    private func slice(_ r: Range<Int>) -> Data { data.subdata(in: (data.startIndex + r.lowerBound)..<(data.startIndex + r.upperBound)) }

    public func firstFrame(maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(Self.completeJPEG(slice(frames[0])) as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary)
    }

    /// Motion JPEG frames may omit the Huffman tables; a plain JPEG decoder needs them.
    static func completeJPEG(_ frame: Data) -> Data {
        guard frame.count > 4 else { return frame }
        var p = frame.startIndex + 2
        while p + 4 <= frame.endIndex, frame[p] == 0xFF {
            if frame[p + 1] == 0xC4 { return frame }
            if frame[p + 1] == 0xDA { break }
            p += 2 + (Int(frame[p + 2]) << 8 | Int(frame[p + 3]))
        }
        return frame.prefix(2) + huffmanTables + frame.dropFirst(2)
    }

    static let huffmanTables = Data(base64Encoded: "/8QBogAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoLAQADAQEBAQEBAQEBAAAAAAAAAQIDBAUGBwgJCgsQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+hEAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6")!

    // MARK: MP4

    public func writeMP4(to url: URL, date: Date) async throws {
        guard let first = CGImageSourceCreateWithData(Self.completeJPEG(slice(frames[0])) as CFData, nil)
            .flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) else { throw Failure.badFrame }
        let width = first.width & ~1, height = first.height & ~1
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        writer.metadata = [Self.creationDate(date)]

        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(4_000_000, width * height * 6)],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)

        var audioInput: AVAssetWriterInput?, audioFormat: CMAudioFormatDescription?
        if let audio, !sound.isEmpty {
            let frameBytes = UInt32(audio.channels * audio.bits / 8)
            var asbd = AudioStreamBasicDescription(
                mSampleRate: Double(audio.sampleRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsPacked | (audio.bits == 16 ? kAudioFormatFlagIsSignedInteger : 0),
                mBytesPerPacket: frameBytes, mFramesPerPacket: 1, mBytesPerFrame: frameBytes,
                mChannelsPerFrame: UInt32(audio.channels), mBitsPerChannel: UInt32(audio.bits), mReserved: 0)
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                           magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: audio.channels, AVEncoderBitRateKey: 96_000 * audio.channels])
            writer.add(input)
            audioInput = input
        }

        guard writer.startWriting() else { throw Failure.writer(writer.error) }
        writer.startSession(atSourceTime: .zero)
        do {
            // Feed the tracks concurrently: the writer holds one back until the other catches up.
            let soundInput = audioInput, soundFormat = audioFormat
            async let videoDone: Void = writeFrames(video, adaptor, writer, width, height)
            async let audioDone: Void = writeSound(soundInput, soundFormat, writer)
            _ = try await (videoDone, audioDone)
        } catch {
            writer.cancelWriting()
            throw error
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.writer(writer.error) }
        try Self.stampMP4(url, date: date)
    }

    private static func creationDate(_ date: Date) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .commonIdentifierCreationDate
        item.value = ISO8601DateFormatter().string(from: date) as NSString
        return item
    }

    /// AVFoundation always writes "now" in the movie and track headers, which
    /// is the date most software reads. Overwrite it in place.
    static func stampMP4(_ url: URL, date: Date) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let seconds = UInt32(clamping: Int(date.timeIntervalSince1970) + 2_082_844_800) // counted from 1904
        let stamp = withUnsafeBytes(of: seconds.bigEndian) { Data($0) }
        func walk(_ start: UInt64, _ end: UInt64) throws {
            var p = start
            while p + 8 <= end {
                try file.seek(toOffset: p)
                guard let head = try file.read(upToCount: 16), head.count >= 8 else { return }
                var size = head.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                if size == 1, head.count == 16 { size = head.suffix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
                guard size >= 8, size <= end - p else { return }
                switch String(decoding: head[4..<8], as: UTF8.self) {
                case "moov", "trak", "mdia": try walk(p + 8, p + size)
                case "mvhd", "tkhd", "mdhd":
                    guard head.count > 8, head[8] == 0 else { break } // 32-bit dates
                    try file.seek(toOffset: p + 12)
                    try file.write(contentsOf: stamp + stamp)
                default: break
                }
                p += size
            }
        }
        try walk(0, file.seekToEnd())
    }

    /// Copies an MP4 without re-encoding, replacing its creation date.
    static func copyMP4(_ source: URL, to target: URL, date: Date) async throws {
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough)
        else { throw Failure.writer(nil) }
        export.outputURL = target
        export.outputFileType = .mp4
        export.metadata = [creationDate(date)]
        await export.export()
        guard export.status == .completed else { throw Failure.writer(export.error) }
        try stampMP4(target, date: date)
    }

    private func writeFrames(_ input: AVAssetWriterInput, _ adaptor: AVAssetWriterInputPixelBufferAdaptor,
                             _ writer: AVAssetWriter, _ width: Int, _ height: Int) async throws {
        defer { input.markAsFinished() } // even on failure, or the other track waits forever
        var last: (range: Range<Int>, buffer: CVPixelBuffer)?
        for (index, range) in frames.enumerated() {
            try await ready(input, writer)
            try autoreleasepool {
                let buffer = try last?.range == range ? last!.buffer : pixelBuffer(range, width, height, pool: adaptor.pixelBufferPool)
                last = (range, buffer)
                let time = CMTimeMultiply(frameDuration, multiplier: Int32(index))
                guard adaptor.append(buffer, withPresentationTime: time) else { throw Failure.writer(writer.error) }
            }
        }
    }

    private func writeSound(_ input: AVAssetWriterInput?, _ format: CMAudioFormatDescription?, _ writer: AVAssetWriter) async throws {
        guard let input, let format, let audio else { return }
        defer { input.markAsFinished() }
        var written = 0
        for range in sound {
            let frameBytes = audio.channels * audio.bits / 8
            let count = range.count / frameBytes
            guard count > 0 else { continue }
            try await ready(input, writer)
            let bytes = slice(range.lowerBound..<(range.lowerBound + count * frameBytes))
            let time = CMTime(value: CMTimeValue(written), timescale: CMTimeScale(audio.sampleRate))
            guard input.append(try sampleBuffer(bytes, count, format, time)) else { throw Failure.writer(writer.error) }
            written += count
        }
    }

    private func ready(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) async throws {
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw Failure.writer(writer.error) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func pixelBuffer(_ range: Range<Int>, _ width: Int, _ height: Int, pool: CVPixelBufferPool?) throws -> CVPixelBuffer {
        guard let pool, let source = CGImageSourceCreateWithData(Self.completeJPEG(slice(range)) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.badFrame }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw Failure.badFrame }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw Failure.badFrame }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    private func sampleBuffer(_ bytes: Data, _ count: Int, _ format: CMAudioFormatDescription, _ time: CMTime) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?, sample: CMSampleBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes.count,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw Failure.writer(nil) }
        _ = bytes.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        }
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                             sampleCount: count, presentationTimeStamp: time,
                                                             packetDescriptions: nil, sampleBufferOut: &sample)
        guard let sample else { throw Failure.writer(nil) }
        return sample
    }
}
