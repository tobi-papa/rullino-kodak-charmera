import AVKit
import RullinoCore
import SwiftUI

/// Full-window preview with arrow-key navigation.
struct Viewer: View {
    let shot: Shot
    let position: String
    let step: (Int) -> Void
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(shot.date, format: .dateTime.day().month(.wide).year().hour().minute())
                Text(position).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Text(shot.isNew ? "Solo sulla Charmera" : "Scaricata").foregroundStyle(shot.isNew ? Color.amber : .secondary)
                Button("Chiudi", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.plain).padding(.leading, 10)
            }
            .padding(16)
            HStack {
                arrow("chevron.left", "Precedente", -1)
                Group {
                    if shot.kind == .video { VideoPreview(shot: shot) } else { ShotImage(shot: shot, size: 2400) }
                }
                .id(shot.id).frame(maxWidth: .infinity, maxHeight: .infinity)
                arrow("chevron.right", "Successiva", 1)
            }
            .padding(.bottom, 20)
        }
        .background(Color.film)
        .focusable().focusEffectDisabled().focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.space) { close(); return .handled }
    }

    private func arrow(_ symbol: String, _ label: LocalizedStringKey, _ offset: Int) -> some View {
        Button { step(offset) } label: { Image(systemName: symbol).font(.title).frame(width: 56, height: 120).contentShape(.rect) }
            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(label)
    }
}

/// SwiftUI's own VideoPlayer crashes in apps built with Swift packages.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
}

/// Camera videos are converted to a temporary MP4, which plays reliably.
private struct VideoPreview: View {
    let shot: Shot
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let player { PlayerView(player: player) }
            else if failed { ContentUnavailableView("Non riesco ad aprire questo video", systemImage: "video.slash") }
            else { ShotImage(shot: shot, size: 480); ProgressView() }
        }
        .task {
            do {
                let url = try await Self.playable(shot)
                try Task.checkCancellation()
                player = AVPlayer(url: url); player?.play()
            } catch is CancellationError {} catch { failed = true }
        }
        .onDisappear { player?.pause() }
    }

    private static func playable(_ shot: Shot) async throws -> URL {
        guard shot.url.pathExtension.lowercased() == "avi" else { return shot.url }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Rullino-anteprime")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ready = folder.appending(path: shot.key + ".mp4")
        if FileManager.default.fileExists(atPath: ready.path) { return ready }
        let partial = folder.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: partial) }
        let source = shot.url, date = shot.date
        let work = Task.detached { try await AVIVideo(data: Data(contentsOf: source)).writeMP4(to: partial, date: date) }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try? FileManager.default.moveItem(at: partial, to: ready)
        return ready
    }
}
