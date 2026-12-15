import RullinoCore
import SwiftUI
import UniformTypeIdentifiers

/// A darkroom-style contact sheet: strips of six frames on black film.
@MainActor
enum ContactSheet {
    static let limit = 36

    static func export(_ shots: [Shot]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = String(localized: "Provino.png")
        if shots.count > limit { panel.message = String(localized: "Il provino contiene al massimo \(limit) scatti: userò i primi.") }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await render(Array(shots.prefix(limit)), to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { Store.shared.message = String(localized: "Non riesco a creare il provino: \(error.localizedDescription)") }
        }
    }

    static func render(_ shots: [Shot], to url: URL) async throws {
        var frames: [(Shot, CGImage?)] = []
        for shot in shots { frames.append((shot, await Thumbnails.shared.image(for: shot, size: 480))) }
        let renderer = ImageRenderer(content: Sheet(frames: frames))
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }

    private struct Sheet: View {
        let frames: [(Shot, CGImage?)]
        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(stride(from: 0, to: frames.count, by: 6)), id: \.self) { start in
                    VStack(spacing: 5) {
                        holes
                        HStack(spacing: 8) {
                            ForEach(start..<min(start + 6, frames.count), id: \.self) { i in
                                VStack(alignment: .leading, spacing: 3) {
                                    ZStack {
                                        Color.black
                                        if let image = frames[i].1 { Image(decorative: image, scale: 1).resizable().scaledToFit() }
                                    }
                                    .frame(width: 200, height: 150)
                                    HStack {
                                        Text("\(i + 1)")
                                        Spacer()
                                        Text(frames[i].0.date, format: .dateTime.day(.twoDigits).month(.twoDigits).year(.twoDigits))
                                    }
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(Color.amber)
                                }
                                .frame(width: 200)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        holes
                    }
                    .padding(.vertical, 6).frame(width: 1260).background(Color.film)
                }
            }
            .padding(30).background(.white)
        }
        private var holes: some View {
            HStack(spacing: 14) {
                ForEach(0..<45, id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 14, height: 9) }
            }
        }
    }
}
