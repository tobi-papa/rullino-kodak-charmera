import Foundation

/// Remembers what has been imported, across sessions and camera reconnections.
public struct Catalog: Codable, Sendable {
    public struct Record: Codable, Sendable {
        public var path: String
        public var root: String
        public var kind: MediaKind
        public var date: Date
        public var photosID: String?

        public init(path: String, root: String, kind: MediaKind, date: Date, photosID: String? = nil) {
            self.path = path; self.root = root; self.kind = kind; self.date = date; self.photosID = photosID
        }
    }

    public var records: [String: Record] = [:]
    /// Dates corrected by the user before importing.
    public var dates: [String: Date] = [:]
    /// How far off the camera's clock is, for shots without a corrected date.
    public var clockOffset: TimeInterval?

    public init() {}

    /// A missing catalog is a first run; an unreadable one is set aside, never overwritten.
    public static func load(_ url: URL) -> Catalog {
        guard let data = try? Data(contentsOf: url) else { return Catalog() }
        if let catalog = try? JSONDecoder().decode(Catalog.self, from: data) { return catalog }
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))"))
        return Catalog()
    }

    public func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
