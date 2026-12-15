import AVFoundation
import ImageIO
import RullinoCore
import SwiftUI

/// Loads thumbnails a few at a time: the camera's USB link is slow.
actor Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, CGImage>()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func image(for shot: Shot, size: Int) async -> CGImage? {
        let id = "\(shot.key)-\(size)" as NSString
        if let hit = cache.object(forKey: id) { return hit }
        if running >= 4 { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
        defer { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }
        if Task.isCancelled { return nil }
        let url = shot.url
        let image = await Task.detached(priority: .userInitiated) { await Self.load(url, size) }.value
        if let image { cache.setObject(image, forKey: id) }
        return image
    }

    private static func load(_ url: URL, _ size: Int) async -> CGImage? {
        switch url.pathExtension.lowercased() {
        case "avi":
            guard let handle = try? FileHandle(forReadingFrom: url), let head = try? handle.read(upToCount: 2_000_000) else { return nil }
            return (try? AVIVideo(data: head))?.firstFrame(maxPixel: size)
        case "mp4":
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.maximumSize = CGSize(width: size, height: size)
            return try? await generator.image(at: .zero).image
        default:
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
        }
    }
}

struct ShotImage: View {
    let shot: Shot
    let size: Int
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark").font(.title2).foregroundStyle(.secondary)
            } else { Color.white.opacity(0.05) }
        }
        .task(id: shot.url) {
            let loaded = await Thumbnails.shared.image(for: shot, size: size)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}
