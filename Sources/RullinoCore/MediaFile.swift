import CryptoKit
import Foundation

public enum MediaKind: String, Codable, Sendable { case photo, video }

/// A photo or video as found on the camera, or copied from it by hand.
public struct MediaFile: Sendable {
    public let url: URL
    public let kind: MediaKind
    /// Identifies the shot by content: the camera reuses file names, and FAT
    /// timestamps can move with the time zone.
    public let key: String
    public let size: Int
    public let date: Date
    public let hasCharmeraDate: Bool

    static let headLength = 128 * 1024

    public init(url: URL) throws {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": kind = .photo
        case "avi": kind = .video
        default: throw CocoaError(.fileReadUnsupportedScheme)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: Self.headLength) ?? Data()
        size = Int(try handle.seekToEnd())
        guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        self.url = url
        key = SHA256.hash(data: head).prefix(16).map { String(format: "%02x", $0) }.joined() + "-\(size)"
        let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        // The date inside videos is always 2010-06-29, so only the file's own date is useful.
        let info = kind == .photo ? CharmeraEXIF.info(from: head) : CharmeraEXIF.Info()
        date = info.date ?? modified ?? .distantPast
        hasCharmeraDate = info.hasCharmeraDate
    }
}

public enum CameraCard {
    /// The card changed since it was read, so the file may be another shot.
    public struct Changed: Error {}

    /// Permanently deletes one shot, but only if the file is still that shot.
    public static func delete(_ url: URL, key: String) throws {
        guard try MediaFile(url: url).key == key else { throw Changed() }
        try FileManager.default.removeItem(at: url)
        // Finder may have left a companion file next to it.
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appending(path: "._" + url.lastPathComponent))
    }
}

public enum MediaScanner {
    static func walk(_ root: URL) -> [URL] {
        let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        return (files?.allObjects as? [URL] ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    /// Every readable shot on the camera, oldest first.
    public static func camera(_ volume: URL) -> [MediaFile] {
        walk(volume.appending(path: "DCIM")).compactMap { try? MediaFile(url: $0) }.sorted(by: order)
    }

    /// Untouched camera files somebody already copied into the library folder,
    /// plus a name index used to find imported files that were moved around.
    ///
    /// Only files named like the camera's, or exactly as big as one of its
    /// shots, are opened: the folder may hold thousands of unrelated photos.
    public static func library(_ root: URL, knownPaths: Set<String>, cameraSizes: Set<Int>) -> (loose: [MediaFile], byName: [String: URL]) {
        var loose: [MediaFile] = [], byName: [String: URL] = [:]
        for url in walk(root) {
            byName[url.lastPathComponent] = url
            guard !knownPaths.contains(url.path),
                  url.lastPathComponent.range(of: #"^(PICT|MOVI)\d{4}"#, options: [.regularExpression, .caseInsensitive]) != nil
                    || cameraSizes.contains((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1),
                  let file = try? MediaFile(url: url) else { continue }
            loose.append(file)
        }
        return (loose, byName)
    }

    static func order(_ a: MediaFile, _ b: MediaFile) -> Bool {
        a.date != b.date ? a.date < b.date
            : a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
    }

    /// The card has no reliable name, so also look for the camera's own
    /// SPIDCIM folder or its unmistakable date format.
    public static func findCamera() -> URL? {
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeNameKey, .volumeIsInternalKey], options: .skipHiddenVolumes) ?? []
        return volumes.first(where: isCharmera)
    }

    static func isCharmera(_ volume: URL) -> Bool {
        let dcim = volume.appending(path: "DCIM")
        var isDirectory: ObjCBool = false
        guard volume.path != "/", FileManager.default.fileExists(atPath: dcim.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let values = try? volume.resourceValues(forKeys: [.volumeNameKey, .volumeIsInternalKey]),
              values.volumeIsInternal != true else { return false }
        let name = values.volumeName?.lowercased() ?? ""
        if name.hasPrefix("untitled") || name.contains("charmera") || name.contains("kodak")
            || FileManager.default.fileExists(atPath: volume.appending(path: "SPIDCIM").path) { return true }
        let photos = walk(dcim).filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }.prefix(5)
        return photos.contains { (try? MediaFile(url: $0))?.hasCharmeraDate == true }
    }
}
