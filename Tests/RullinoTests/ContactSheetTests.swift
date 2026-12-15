import XCTest
@testable import Rullino

final class ContactSheetTests: XCTestCase {
    /// SHEET_PHOTOS: a folder of JPEGs. SHEET_OUT: where to leave the PNG for a look.
    @MainActor func testRendersStrips() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["SHEET_PHOTOS"], let out = env["SHEET_OUT"] else { throw XCTSkip("SHEET_PHOTOS not set") }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jpg" }.sorted { $0.path < $1.path }.prefix(8)
        let shots = files.map { Shot(id: $0.path, key: $0.path, kind: .photo, date: .now, local: $0, inPhotos: false) }
        try await ContactSheet.render(shots, to: URL(fileURLWithPath: out))
        XCTAssertNotNil(NSImage(contentsOfFile: out))
    }
}
