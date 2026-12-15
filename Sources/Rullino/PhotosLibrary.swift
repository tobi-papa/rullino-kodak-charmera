import Photos

/// Adds imported shots to an album of the Photos app.
enum PhotosLibrary {
    struct Album: Identifiable, Hashable { let id: String, title: String }
    enum Failure: LocalizedError {
        case denied, noAlbum
        var errorDescription: String? {
            switch self {
            case .denied: String(localized: "Rullino non ha accesso a Foto. Puoi darlo in Impostazioni di Sistema › Privacy e sicurezza › Foto.")
            case .noAlbum: String(localized: "Non riesco a creare l'album in Foto.")
            }
        }
    }

    static func authorize() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { throw Failure.denied }
    }

    static func albums() -> [Album] {
        var result: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { album, _, _ in result.append(Album(id: album.localIdentifier, title: album.localizedTitle ?? String(localized: "Senza nome"))) }
        return result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func createAlbum(_ title: String) async throws -> Album {
        var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            id = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title).placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id else { throw Failure.noAlbum }
        return Album(id: id, title: title)
    }

    static func setDate(_ date: Date, of id: String) async throws {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return }
        try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest(for: asset).creationDate = date }
    }

    static func add(_ url: URL, isVideo: Bool, date: Date, albumID: String) async throws -> String {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject
        else { throw Failure.noAlbum }
        var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
            request.creationDate = date
            guard let placeholder = request.placeholderForCreatedAsset else { return }
            id = placeholder.localIdentifier
            PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
        }
        guard let id else { throw Failure.noAlbum }
        return id
    }
}
