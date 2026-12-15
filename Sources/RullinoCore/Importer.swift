import Foundation
import ImageIO

public enum FolderLayout: String, CaseIterable, Sendable { case flat, month, day }

public struct Importer: Sendable {
    public var root: URL
    public var layout: FolderLayout
    public var convertVideos: Bool

    public init(root: URL, layout: FolderLayout, convertVideos: Bool) {
        self.root = root; self.layout = layout; self.convertVideos = convertVideos
    }

    /// Copies one shot into the library and returns the new file. The source is
    /// only read; a half-written file never appears under its final name.
    public func importFile(_ file: MediaFile, date: Date) async throws -> URL {
        let fm = FileManager.default
        let folder = folder(for: date)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appending(path: ".rullino-\(UUID().uuidString)")
        let converted = temp.appendingPathExtension("mp4")
        defer { try? fm.removeItem(at: temp); try? fm.removeItem(at: converted) }

        var ready = temp, ext = file.kind == .photo ? "jpg" : "avi"
        switch file.kind {
        case .photo:
            let original = try Data(contentsOf: file.url)
            let fixed = try? CharmeraEXIF.repaired(original, date: date)
            try (fixed.flatMap { Self.isReadable($0) ? $0 : nil } ?? original).write(to: temp)
        case .video:
            try Data(contentsOf: file.url).write(to: temp)
            if convertVideos {
                do {
                    try await AVIVideo(data: Data(contentsOf: temp, options: .alwaysMapped)).writeMP4(to: converted, date: date)
                    ready = converted; ext = "mp4"
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // An unusual video is still worth saving as it is.
                }
            }
        }
        try fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: ready.path)

        return try place(ready, ext, date)
    }

    /// Gives an imported file a new date, inside and out, and returns its new place.
    public func redate(_ url: URL, kind: MediaKind, to date: Date) async throws -> URL {
        let fm = FileManager.default, ext = url.pathExtension
        let folder = folder(for: date)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appending(path: ".rullino-\(UUID().uuidString).\(ext)")
        defer { try? fm.removeItem(at: temp) }
        switch kind {
        case .photo: try CharmeraEXIF.repaired(Data(contentsOf: url), date: date).write(to: temp)
        case .video where ext == "mp4": try await AVIVideo.copyMP4(url, to: temp, date: date)
        case .video: try fm.copyItem(at: url, to: temp)
        }
        try fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: temp.path)
        let target = try place(temp, ext, date)
        try fm.removeItem(at: url)
        // Drop the month or day folder if this was its last shot (rmdir refuses non-empty ones).
        var old = url.deletingLastPathComponent()
        while old.path.hasPrefix(root.path + "/"), rmdir(old.path) == 0 { old.deleteLastPathComponent() }
        return target
    }

    private func place(_ ready: URL, _ ext: String, _ date: Date) throws -> URL {
        let fm = FileManager.default, folder = folder(for: date), base = Self.name(date)
        var target = folder.appending(path: "\(base).\(ext)"), n = 2
        while fm.fileExists(atPath: target.path) {
            target = folder.appending(path: "\(base)-\(n).\(ext)"); n += 1
        }
        try fm.moveItem(at: ready, to: target)
        return target
    }

    func folder(for date: Date) -> URL {
        let name = Self.name(date)
        switch layout {
        case .flat: return root
        case .month: return root.appending(path: "\(name.prefix(4))/\(name.prefix(7))")
        case .day: return root.appending(path: "\(name.prefix(4))/\(name.prefix(10))")
        }
    }

    /// Sorts chronologically even when sorted by name.
    static func name(_ date: Date) -> String {
        CharmeraEXIF.format(date).replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: " ", with: "_")
    }

    static func isReadable(_ jpeg: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}
