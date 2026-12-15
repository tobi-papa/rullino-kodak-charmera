import AppKit
import Observation
import RullinoCore

struct Shot: Identifiable, Equatable {
    let id: String
    let key: String
    let kind: MediaKind
    var date: Date
    var camera: URL?
    var local: URL?
    var inPhotos: Bool
    /// Copied into the folder by hand: shown, but never rewritten.
    var isLoose = false

    var isNew: Bool { local == nil }
    var url: URL { local ?? camera! }
}

/// A deletion waiting for the user's confirmation.
struct Deletion: Identifiable {
    enum Place { case camera, mac, both }
    let id = UUID()
    let place: Place
    let shots: [Shot]
    /// Shots with no copy that can be seen right now on the other side
    /// (for `both`: not on the Mac, so not recoverable from the Trash).
    let onlyHere: [Shot]
}

enum Filter: CaseIterable { case all, new, local }

@MainActor @Observable
final class Store {
    static let shared = Store()

    private(set) var shots: [Shot] = []
    private(set) var camera: URL?
    private(set) var isScanning = false
    private(set) var progress: (done: Int, total: Int)?
    private(set) var albums: [PhotosLibrary.Album] = []
    /// What gets hidden is also deselected, so nothing unseen is imported.
    var filter = Filter.all { didSet { selection.formIntersection(visible.map(\.id)) } }
    var selection: Set<String> = []
    var message: String?
    var deletion: Deletion?
    private(set) var hasClockOffset = false

    var root: URL { didSet { defaults.set(root.path, forKey: "root"); refresh() } }
    var layout: FolderLayout { didSet { defaults.set(layout.rawValue, forKey: "layout") } }
    var convertVideos: Bool { didSet { defaults.set(convertVideos, forKey: "convertVideos") } }
    private(set) var album: PhotosLibrary.Album?
    private(set) var usePhotos: Bool { didSet { defaults.set(usePhotos, forKey: "usePhotos") } }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let catalogURL: URL
    @ObservationIgnored private var catalog: Catalog
    @ObservationIgnored private var cameraFiles: [String: MediaFile] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var importTask: Task<Void, Never>?

    var isImporting: Bool { progress != nil }
    var rootAvailable: Bool { !root.path.hasPrefix("/Volumes/") || FileManager.default.fileExists(atPath: root.path) }
    var newCount: Int { shots.count { $0.isNew } }
    var visible: [Shot] {
        switch filter {
        case .all: shots
        case .new: shots.filter(\.isNew)
        case .local: shots.filter { !$0.isNew }
        }
    }
    var selected: [Shot] { shots.filter { selection.contains($0.id) } }
    /// With a selection, only its new shots; otherwise everything new.
    var toImport: [Shot] { (selection.isEmpty ? shots : selected).filter(\.isNew) }

    private init() {
        root = defaults.string(forKey: "root").map { URL(fileURLWithPath: $0) } ?? URL.picturesDirectory.appending(path: "Charmera")
        layout = defaults.string(forKey: "layout").flatMap(FolderLayout.init) ?? .month
        convertVideos = defaults.object(forKey: "convertVideos") as? Bool ?? true
        usePhotos = defaults.bool(forKey: "usePhotos")
        if let id = defaults.string(forKey: "albumID") {
            album = .init(id: id, title: defaults.string(forKey: "albumTitle") ?? "Charmera")
        }
        catalogURL = defaults.string(forKey: "catalog").map { URL(fileURLWithPath: $0) }
            ?? URL.applicationSupportDirectory.appending(path: "Rullino/catalogo.json")
        catalog = Catalog.load(catalogURL)
        hasClockOffset = catalog.clockOffset != nil

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Store.shared.refresh() }
            }
        }
        refresh()
    }

    // MARK: Scanning

    func refresh() {
        guard !isImporting else { return }
        generation += 1
        let current = generation, root = root, records = catalog.records, dates = catalog.dates, offset = catalog.clockOffset ?? 0
        isScanning = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Self.scan(root: root, records: records, dates: dates, offset: offset)
            }.value
            guard current == generation else { return }
            camera = result.camera
            shots = result.shots
            cameraFiles = result.files
            for (key, path) in result.moved { catalog.records[key]?.path = path }
            if !result.moved.isEmpty { save() }
            selection.formIntersection(shots.map(\.id))
            isScanning = false
        }
    }

    private struct ScanResult: Sendable {
        var camera: URL?, shots: [Shot], files: [String: MediaFile], moved: [String: String]
    }

    private nonisolated static func scan(root: URL, records: [String: Catalog.Record], dates: [String: Date],
                                         offset: TimeInterval) -> ScanResult {
        // "-camera <folder>" stands in for the real thing when testing.
        let camera = UserDefaults.standard.string(forKey: "camera").map { URL(fileURLWithPath: $0) } ?? MediaScanner.findCamera()
        let onCamera = camera.map(MediaScanner.camera) ?? []
        let (loose, byName) = MediaScanner.library(root, knownPaths: Set(records.values.map(\.path)),
                                                     cameraSizes: Set(onCamera.map(\.size)))

        var byKey: [String: Shot] = [:], moved: [String: String] = [:]
        for (key, record) in records where !record.path.isEmpty {
            var url = URL(fileURLWithPath: record.path)
            if !FileManager.default.fileExists(atPath: url.path) {
                if let found = byName[url.lastPathComponent] {
                    url = found; moved[key] = found.path
                } else if FileManager.default.fileExists(atPath: record.root) {
                    continue // deleted by the user: can be imported again
                }
                // Otherwise the library disk is just disconnected: still imported.
            }
            byKey[key] = Shot(id: key, key: key, kind: record.kind, date: record.date, local: url, inPhotos: record.photosID != nil)
        }
        for file in loose where byKey[file.key] == nil {
            byKey[file.key] = Shot(id: file.key, key: file.key, kind: file.kind, date: file.date, local: file.url, inPhotos: false, isLoose: true)
        }
        var files: [String: MediaFile] = [:]
        for file in onCamera {
            files[file.key] = file
            let date = dates[file.key] ?? file.date.addingTimeInterval(offset)
            byKey[file.key, default: Shot(id: file.key, key: file.key, kind: file.kind, date: date, inPhotos: false)].camera = file.url
            if byKey[file.key]?.isLoose == true { byKey[file.key]?.date = date }
        }
        let shots = byKey.values.sorted {
            $0.date != $1.date ? $0.date < $1.date
                : $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        return ScanResult(camera: camera, shots: shots, files: files, moved: moved)
    }

    // MARK: Import

    func startImport() {
        let queue = toImport
        guard !queue.isEmpty, !isImporting else { return }
        guard rootAvailable else {
            message = String(localized: "Il disco con la cartella \"\(root.lastPathComponent)\" non è collegato.")
            return
        }
        run(queue)
    }

    func sendToPhotos(_ shots: [Shot]) { run(shots.filter { !$0.isNew && !$0.inPhotos }, forcePhotos: true) }

    private func run(_ queue: [Shot], forcePhotos: Bool = false) {
        guard !queue.isEmpty, !isImporting else { return }
        progress = (0, queue.count)
        let importer = Importer(root: root, layout: layout, convertVideos: convertVideos)
        importTask = Task {
            var failures: [String] = [], photosError: String?, photosAlbum: PhotosLibrary.Album?
            if usePhotos || forcePhotos {
                do { photosAlbum = try await readyAlbum() } catch { photosError = error.localizedDescription }
            }
            for (index, shot) in queue.enumerated() {
                if Task.isCancelled { break }
                do {
                    let url: URL
                    if let local = shot.local {
                        url = local
                    } else {
                        guard let file = cameraFiles[shot.key] else { continue }
                        url = try await Task.detached { try await importer.importFile(file, date: shot.date) }.value
                    }
                    var record = catalog.records[shot.key]
                        ?? .init(path: url.path, root: root.path, kind: shot.kind, date: shot.date)
                    record.path = url.path
                    if shot.isNew {
                        record.root = root.path
                        record.date = shot.date
                        // The name may have belonged to a shot deleted since.
                        for (key, other) in catalog.records where other.path == url.path { catalog.records[key]?.path = "" }
                    }
                    catalog.records[shot.key] = record
                    update(shot.key) { $0.local = url }
                    save()
                    if let photosAlbum, record.photosID == nil {
                        do {
                            record.photosID = try await PhotosLibrary.add(url, isVideo: shot.kind == .video, date: shot.date, albumID: photosAlbum.id)
                            catalog.records[shot.key] = record
                            update(shot.key) { $0.inPhotos = true }
                            save()
                        } catch { photosError = error.localizedDescription }
                    }
                } catch { failures.append("\(shot.url.lastPathComponent): \(error.localizedDescription)") }
                progress = (index + 1, queue.count)
            }
            progress = nil
            selection = []
            if !failures.isEmpty {
                message = String(localized: "Scatti non importati: \(failures.count). Sono ancora sulla Charmera.") + "\n\n" + failures.prefix(5).joined(separator: "\n")
            } else if let photosError {
                message = String(localized: "I file sono nella cartella, ma non tutti sono arrivati in Foto.") + "\n\n\(photosError)"
            }
            refresh()
        }
    }

    func cancelImport() { importTask?.cancel() }

    private func update(_ key: String, _ change: (inout Shot) -> Void) {
        if let i = shots.firstIndex(where: { $0.key == key }) { change(&shots[i]) }
    }

    private func save() {
        do { try catalog.save(catalogURL) } catch { message = String(localized: "Non riesco a salvare il catalogo: \(error.localizedDescription)") }
    }

    // MARK: Photos

    func setUsePhotos(_ on: Bool) {
        usePhotos = on
        guard on else { return }
        Task {
            do {
                try await PhotosLibrary.authorize()
                albums = PhotosLibrary.albums()
            } catch { usePhotos = false; message = error.localizedDescription }
        }
    }

    func loadAlbums() {
        guard usePhotos, albums.isEmpty else { return }
        setUsePhotos(true)
    }

    func choose(_ new: PhotosLibrary.Album) {
        album = new
        defaults.set(new.id, forKey: "albumID")
        defaults.set(new.title, forKey: "albumTitle")
    }

    func createAlbum(_ title: String) {
        Task {
            do {
                try await PhotosLibrary.authorize()
                choose(try await PhotosLibrary.createAlbum(title))
                albums = PhotosLibrary.albums()
            } catch { message = error.localizedDescription }
        }
    }

    private func readyAlbum() async throws -> PhotosLibrary.Album {
        try await PhotosLibrary.authorize()
        albums = PhotosLibrary.albums()
        if let album, albums.contains(where: { $0.id == album.id }) { return album }
        let title = album?.title ?? "Charmera"
        let ready: PhotosLibrary.Album
        if let existing = albums.first(where: { $0.title == title }) { ready = existing }
        else { ready = try await PhotosLibrary.createAlbum(title) }
        choose(ready)
        return ready
    }

    // MARK: Deleting

    var cameraShotsAlreadySaved: [Shot] { shots.filter { $0.camera != nil && Self.isSaved($0) } }

    private static func isSaved(_ shot: Shot) -> Bool {
        guard let local = shot.local else { return false }
        let size = try? FileManager.default.attributesOfItem(atPath: local.path)[.size] as? Int
        return (size ?? 0) > 0
    }

    func askToDelete(_ targets: [Shot], from place: Deletion.Place) {
        guard !isImporting else { return }
        switch place {
        case .camera:
            let there = targets.filter { $0.camera != nil }
            guard !there.isEmpty else { return }
            deletion = Deletion(place: place, shots: there, onlyHere: there.filter { !Self.isSaved($0) })
        case .mac:
            let there = targets.filter(Self.isSaved)
            guard !there.isEmpty else { return }
            deletion = Deletion(place: place, shots: there, onlyHere: there.filter { $0.camera == nil })
        case .both:
            guard !targets.isEmpty else { return }
            deletion = Deletion(place: place, shots: targets, onlyHere: targets.filter { !Self.isSaved($0) })
        }
    }

    /// The camera has no trash, so there it is permanent. On the Mac files go to the Trash.
    func delete(_ targets: [Shot], from place: Deletion.Place) {
        guard !targets.isEmpty, !isImporting else { return }
        progress = (0, targets.count)
        importTask = Task {
            var failures: [String] = []
            for (index, shot) in targets.enumerated() {
                if Task.isCancelled { break }
                do {
                    // Don't start on a pair that can't be finished, e.g. library disk unplugged.
                    if place == .both, shot.local != nil, !Self.isSaved(shot) { throw CocoaError(.fileNoSuchFile) }
                    // Camera first: if that fails, the copy on the Mac stays.
                    if place != .mac, let url = shot.camera {
                        try await Task.detached { try CameraCard.delete(url, key: shot.key) }.value
                    }
                    if place != .camera, let url = shot.local {
                        try await Task.detached { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }.value
                        // Keep the record: it knows the shot is already in Photos.
                        catalog.records[shot.key]?.path = ""
                        if !shot.isLoose { catalog.dates[shot.key] = shot.date }
                        save()
                    }
                } catch is CameraCard.Changed {
                    failures.append(String(localized: "\(shot.url.lastPathComponent): il file sulla Charmera è cambiato"))
                } catch {
                    failures.append("\(shot.url.lastPathComponent): \(error.localizedDescription)")
                }
                progress = (index + 1, targets.count)
            }
            progress = nil
            selection = []
            if !failures.isEmpty {
                message = String(localized: "Scatti non eliminati: \(failures.count).") + "\n\n" + failures.prefix(5).joined(separator: "\n")
            }
            refresh()
        }
    }

    // MARK: Other actions

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = root
        panel.prompt = String(localized: "Usa questa cartella")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let camera, url.path.hasPrefix(camera.path) {
            message = String(localized: "Scegli una cartella sul Mac, non sulla Charmera.")
        } else { root = url }
    }

    /// Moves every target by the same amount, so the order never changes.
    /// Shots already imported get their files (and Photos dates) updated too.
    func shiftDates(of targets: [Shot], by offset: TimeInterval, remember: Bool) {
        guard !isImporting, !targets.isEmpty else { return }
        if remember {
            // Pin what is not being shifted, then use the new offset for future shots.
            let moving = Set(targets.map(\.key))
            for shot in shots where shot.isNew && !moving.contains(shot.key) { catalog.dates[shot.key] = shot.date }
            catalog.clockOffset = (catalog.clockOffset ?? 0) + offset
            hasClockOffset = true
        }
        let importer = Importer(root: root, layout: layout, convertVideos: convertVideos)
        progress = (0, targets.count)
        importTask = Task {
            var failures: [String] = []
            for (index, shot) in targets.enumerated() {
                if Task.isCancelled { break }
                let date = shot.date.addingTimeInterval(offset)
                do {
                    if var record = catalog.records[shot.key], let local = shot.local {
                        var importer = importer
                        importer.root = URL(fileURLWithPath: record.root)
                        let ready = importer
                        record.path = try await Task.detached { try await ready.redate(local, kind: shot.kind, to: date) }.value.path
                        record.date = date
                        catalog.records[shot.key] = record
                        catalog.dates[shot.key] = date
                        save()
                        if let id = record.photosID { try await PhotosLibrary.setDate(date, of: id) }
                    } else if shot.isNew { catalog.dates[shot.key] = date }
                } catch { failures.append("\(shot.url.lastPathComponent): \(error.localizedDescription)") }
                progress = (index + 1, targets.count)
            }
            save()
            progress = nil
            if !failures.isEmpty { message = String(localized: "Date non corrette: \(failures.count).") + "\n\n" + failures.prefix(5).joined(separator: "\n") }
            refresh()
        }
    }

    /// Call after setting the camera's clock. Shots already seen keep their corrected date.
    func clearClockOffset() {
        for shot in shots where shot.isNew { catalog.dates[shot.key] = shot.date }
        catalog.clockOffset = nil
        hasClockOffset = false
        save()
    }

    func eject() {
        guard let camera, !isImporting else { return }
        Task.detached {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: camera)
            } catch {
                await MainActor.run { Store.shared.message = String(localized: "Non riesco a espellere la Charmera: \(error.localizedDescription)") }
            }
        }
    }
}
