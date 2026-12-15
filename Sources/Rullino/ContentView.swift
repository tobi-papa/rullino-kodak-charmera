import RullinoCore
import SwiftUI

extension Color {
    static let film = Color(red: 0.08, green: 0.07, blue: 0.065)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.16)
}

struct ContentView: View {
    @Environment(Store.self) private var store
    @State private var opened: String?
    @State private var anchor: String?
    @State private var dateReference: Shot?
    @FocusState private var focused: Bool

    private var days: [(day: Date, shots: [Shot])] {
        Dictionary(grouping: store.visible) { Calendar.current.startOfDay(for: $0.date) }
            .sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }
    /// Reading order on screen: newest day first, chronological within a day.
    private var ordered: [Shot] { days.flatMap(\.shots) }

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            if store.visible.isEmpty { empty } else { grid }
            ImportBar()
        }
        .background(Color.film)
        .overlay {
            if let id = opened, let shot = ordered.first(where: { $0.id == id }) {
                Viewer(shot: shot, position: position(of: id), step: step, close: { opened = nil; focused = true })
            }
        }
        .navigationTitle("Rullino")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Mostra", selection: $store.filter) {
                    Text("Tutte").tag(Filter.all)
                    Text("Solo su Charmera").tag(Filter.new)
                    Text("Già scaricate").tag(Filter.local)
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Correggi date", systemImage: "calendar.badge.clock") {
                    dateReference = (store.selection.isEmpty ? store.shots : store.selected).first { !$0.isLoose }
                }
                .help("Correggi le date se l'orologio della Charmera era sbagliato")
                .disabled(store.shots.isEmpty || store.isImporting)
                Button("Provino", systemImage: "film") { ContactSheet.export(store.selected) }
                    .help("Crea un provino a contatto con gli scatti selezionati")
                    .disabled(store.selection.isEmpty)
                Menu("Elimina", systemImage: "trash") { DeleteButtons(targets: store.selected) }
                    .help("Elimina gli scatti dalla Charmera o dal Mac")
                    .disabled(store.shots.isEmpty || store.isImporting)
                Button("Espelli", systemImage: "eject") { store.eject() }
                    .help("Espelli la Charmera")
                    .disabled(store.camera == nil || store.isImporting)
            }
        }
        .sheet(item: $dateReference) { DateSheet(reference: $0) }
        .alert("Rullino", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") {}
        } message: { Text(store.message ?? "") }
        .alert(deletionTitle, isPresented: Binding(get: { store.deletion != nil }, set: { if !$0 { store.deletion = nil } }),
               presenting: store.deletion) { deletion in
            switch deletion.place {
            case .camera:
                let saved = deletion.shots.filter { shot in !deletion.onlyHere.contains { $0.id == shot.id } }
                if !deletion.onlyHere.isEmpty, !saved.isEmpty {
                    Button("Elimina solo i \(saved.count) già scaricati", role: .destructive) { store.delete(saved, from: .camera) }
                }
                Button(deletion.onlyHere.isEmpty ? "Elimina dalla Charmera" : "Elimina tutto per sempre", role: .destructive) {
                    store.delete(deletion.shots, from: .camera)
                }
            case .both:
                let saved = deletion.shots.filter { shot in !deletion.onlyHere.contains { $0.id == shot.id } }
                if !deletion.onlyHere.isEmpty, !saved.isEmpty {
                    Button("Elimina solo i \(saved.count) già scaricati", role: .destructive) { store.delete(saved, from: .both) }
                }
                Button(deletion.onlyHere.isEmpty ? "Elimina da entrambi" : "Elimina tutti", role: .destructive) {
                    store.delete(deletion.shots, from: .both)
                }
            case .mac:
                Button("Sposta nel Cestino", role: .destructive) { store.delete(deletion.shots, from: .mac) }
            }
            Button("Annulla", role: .cancel) {}
        } message: { deletion in
            switch (deletion.place, deletion.onlyHere.count) {
            case (.camera, 0): Text("Le copie sul Mac restano. Dalla Charmera l'eliminazione è definitiva.")
            case (.camera, let count): Text("Non ancora sul Mac: \(count). Se li elimini, li perdi per sempre.")
            case (.both, 0): Text("Dalla Charmera l'eliminazione è definitiva. Le copie sul Mac vanno nel Cestino, quelle in Foto restano.")
            case (.both, let count): Text("Non ancora sul Mac: \(count). Questi li perdi per sempre. Le copie sul Mac degli altri vanno nel Cestino.")
            case (.mac, 0): Text("Puoi recuperarli dal Cestino. Le copie sulla Charmera e in Foto restano.")
            case (.mac, let count): Text("Non più sulla Charmera: \(count). Puoi recuperarli dal Cestino finché non lo svuoti. Le copie in Foto restano.")
            }
        }
        .onAppear { store.loadAlbums() }
    }

    private var deletionTitle: Text {
        guard let deletion = store.deletion else { return Text(verbatim: "") }
        switch deletion.place {
        case .camera: return Text("Eliminare dalla Charmera? Scatti: \(deletion.shots.count)")
        case .mac: return Text("Spostare nel Cestino? Scatti: \(deletion.shots.count)")
        case .both: return Text("Eliminare dalla Charmera e dal Mac? Scatti: \(deletion.shots.count)")
        }
    }

    private var subtitle: String {
        guard store.camera != nil else { return String(localized: "Charmera non collegata") }
        return store.newCount == 0 ? String(localized: "Charmera collegata, tutto scaricato")
            : String(localized: "Charmera collegata, \(store.newCount) da scaricare")
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 14)], alignment: .leading, spacing: 14) {
                ForEach(days, id: \.day) { group in
                    Section {
                        ForEach(group.shots) { shot in
                            Cell(shot: shot, selected: store.selection.contains(shot.id))
                                .onTapGesture { click(shot) }
                                .accessibilityAction { toggle(shot) }
                                .contextMenu { menu(shot) }
                        }
                    } header: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(group.day, format: .dateTime.weekday(.wide).day().month(.wide).year())
                                .font(.title3.weight(.semibold))
                            Text("\(group.shots.count)").foregroundStyle(.secondary).monospacedDigit()
                            Spacer()
                            let ids = Set(group.shots.map(\.id)), all = ids.isSubset(of: store.selection)
                            Button(all ? "Deseleziona giorno" : "Seleziona giorno") {
                                if all { store.selection.subtract(ids) } else { store.selection.formUnion(ids) }
                            }
                                .buttonStyle(.plain).foregroundStyle(Color.amber)
                        }
                        .padding(.top, 14)
                    }
                }
            }
            .padding(20)
        }
        .focusable().focusEffectDisabled().focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.space) {
            guard opened == nil, let id = store.selection.contains(anchor ?? "") ? anchor
                : ordered.first(where: { store.selection.contains($0.id) })?.id else { return .ignored }
            opened = id; return .handled
        }
        .onKeyPress(.escape) { store.selection = []; return .handled }
        .onKeyPress(keys: ["a"]) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            store.selection = Set(store.visible.map(\.id)); return .handled
        }
    }

    @ViewBuilder private var empty: some View {
        Group {
            if store.isScanning {
                ProgressView("Leggo gli scatti…")
            } else if store.camera == nil && store.shots.isEmpty {
                ContentUnavailableView("Collega la Charmera", systemImage: "cable.connector",
                                       description: Text("Usa il cavo USB-C. Gli scatti appariranno qui, ordinati per data."))
            } else {
                ContentUnavailableView(store.filter == .new ? "Niente di nuovo" : "Nessuno scatto", systemImage: "checkmark.circle",
                                       description: Text(store.filter == .new ? "Hai già scaricato tutto." : "Qui non c'è ancora nulla."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func menu(_ shot: Shot) -> some View {
        let targets = store.selection.contains(shot.id) ? store.selected : [shot]
        Button("Apri") { opened = shot.id }
        if targets.contains(where: \.isNew) {
            Button("Importa") { store.selection = Set(targets.map(\.id)); store.startImport() }.disabled(store.isImporting)
        }
        if !shot.isLoose {
            Button("Correggi date…") { dateReference = shot }.disabled(store.isImporting)
        }
        let local = targets.compactMap(\.local)
        if !local.isEmpty {
            Button("Mostra nel Finder") { NSWorkspace.shared.activateFileViewerSelecting(local) }
            ShareLink("Condividi…", items: local)
        }
        if targets.contains(where: { !$0.isNew && !$0.inPhotos }) {
            Button("Aggiungi all'album di Foto") { store.sendToPhotos(targets) }.disabled(store.isImporting)
        }
        Divider()
        DeleteButtons(targets: targets)
    }

    private func toggle(_ shot: Shot) {
        store.selection.formSymmetricDifference([shot.id]); anchor = shot.id
    }

    /// Each click adds or removes one shot, shift-click adds a range.
    /// A single handler, so that one click can never do two things.
    private func click(_ shot: Shot) {
        focused = true
        // Read from the click itself: by now the key may already be up.
        let event = NSApp.currentEvent
        let shift = event?.modifierFlags.contains(.shift) ?? false
        if event?.type == .leftMouseUp, event?.clickCount == 2, !shift {
            toggle(shot) // undoes the first click of the pair
            opened = shot.id
        } else if shift, let from = ordered.firstIndex(where: { $0.id == anchor }),
                  let to = ordered.firstIndex(where: { $0.id == shot.id }) {
            store.selection.formUnion(ordered[min(from, to)...max(from, to)].map(\.id))
        } else {
            toggle(shot)
        }
    }

    private func position(of id: String) -> String {
        let index = (ordered.firstIndex { $0.id == id } ?? 0) + 1
        return String(localized: "\(index) di \(ordered.count)")
    }

    private func step(_ offset: Int) {
        guard let i = ordered.firstIndex(where: { $0.id == opened }), ordered.indices.contains(i + offset) else { return }
        opened = ordered[i + offset].id
    }
}

/// Shared by the toolbar, the File menu and the context menu.
struct DeleteButtons: View {
    @Environment(Store.self) private var environment: Store?
    let targets: [Shot]
    private var store: Store { environment ?? .shared } // menus may not inherit the environment

    var body: some View {
        Button("Elimina dalla Charmera…") { store.askToDelete(targets, from: .camera) }
            .disabled(store.isImporting || !targets.contains { $0.camera != nil })
        Button("Sposta nel Cestino del Mac…") { store.askToDelete(targets, from: .mac) }
            .disabled(store.isImporting || !targets.contains { !$0.isNew })
        Button("Elimina da entrambi…") { store.askToDelete(targets, from: .both) }
            .disabled(store.isImporting || !targets.contains { $0.camera != nil } || !targets.contains { !$0.isNew })
        Divider()
        Button("Libera spazio sulla Charmera…") { store.askToDelete(store.cameraShotsAlreadySaved, from: .camera) }
            .disabled(store.isImporting || !store.shots.contains { $0.camera != nil && !$0.isNew })
    }
}

private struct Cell: View {
    let shot: Shot
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ShotImage(shot: shot, size: 480)
                .frame(maxWidth: .infinity).aspectRatio(4 / 3, contentMode: .fit)
                .background(.black).clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.amber : .clear, lineWidth: 3) }
                .overlay(alignment: .topLeading) {
                    if selected || hovering {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(selected ? Color.black : .white, Color.amber).shadow(radius: 3)
                            .padding(8).accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if shot.kind == .video { Image(systemName: "play.circle.fill").font(.title).shadow(radius: 4).padding(8) }
                }
            HStack(spacing: 5) {
                Text(shot.date, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if shot.inPhotos { Image(systemName: "photo.on.rectangle").foregroundStyle(.secondary).help("Anche in Foto") }
                if shot.isNew {
                    Text("Nuova").fontWeight(.semibold).foregroundStyle(Color.amber)
                } else {
                    Label("Scaricata", systemImage: "checkmark").foregroundStyle(.secondary)
                        .help(shot.camera == nil ? "Solo sul Mac" : "Sul Mac e sulla Charmera")
                }
            }
            .font(.caption)
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .draggable(shot.url)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Stays readable when the window is in the background, unlike the system style.
private struct AmberButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10).padding(.vertical, 7)
            .foregroundStyle(enabled ? Color.black : .secondary)
            .background(enabled ? Color.amber : .white.opacity(0.08), in: .rect(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

private struct ImportBar: View {
    @Environment(Store.self) private var store
    @State private var naming = false
    @State private var albumName = "Charmera"

    var body: some View {
        HStack(spacing: 18) {
            Button { store.chooseFolder() } label: {
                Label(store.root.lastPathComponent, systemImage: "folder").lineLimit(1)
            }
            .help("Cartella in cui salvare: \(store.root.path)")
            .disabled(store.isImporting)

            Toggle("Anche in Foto", isOn: Binding(get: { store.usePhotos }, set: { store.setUsePhotos($0) }))
                .toggleStyle(.checkbox).disabled(store.isImporting)
            if store.usePhotos {
                Menu(store.album?.title ?? "Charmera") {
                    ForEach(store.albums) { album in Button(album.title) { store.choose(album) } }
                    Divider()
                    Button("Nuovo album…") { naming = true }
                }
                .fixedSize().help("Album di Foto").disabled(store.isImporting)
            }
            Spacer()
            if let progress = store.progress {
                ProgressView(value: Double(progress.done), total: Double(progress.total)).frame(width: 160)
                Text("\(progress.done) di \(progress.total)").monospacedDigit().foregroundStyle(.secondary)
                Button("Interrompi") { store.cancelImport() }
            } else if store.camera != nil {
                let count = store.toImport.count
                if !store.selection.isEmpty { Button("Deseleziona tutto") { store.selection = [] } }
                Button { store.startImport() } label: {
                    Text(title(count)).fontWeight(.semibold).padding(.horizontal, 6)
                }
                .buttonStyle(AmberButton()).disabled(count == 0)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
        .alert("Nuovo album in Foto", isPresented: $naming) {
            TextField("Nome", text: $albumName)
            Button("Crea") { store.createAlbum(albumName.isEmpty ? "Charmera" : albumName) }
            Button("Annulla", role: .cancel) {}
        }
    }

    private func title(_ count: Int) -> LocalizedStringKey {
        if count == 0 { return store.selection.isEmpty ? "Tutto scaricato" : "Già scaricate" }
        if store.selection.isEmpty { return count == 1 ? "Importa 1 nuova" : "Importa \(count) nuove" }
        return count == 1 ? "Importa 1 selezionata" : "Importa \(count) selezionate"
    }
}

private struct DateSheet: View {
    enum Scope: Hashable { case all, selected, following }
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let reference: Shot
    @State private var date = Date()
    @State private var scope = Scope.all
    @State private var remember = false

    private var targets: [Shot] {
        let pool = store.shots.filter { !$0.isLoose }
        switch scope {
        case .all: return pool
        case .selected: return pool.filter { store.selection.contains($0.id) }
        case .following: return pool.filter { $0.date >= reference.date }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Correggi date").font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 16) {
                ShotImage(shot: reference, size: 480).frame(width: 180, height: 135).clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 10) {
                    Text("Quando hai fatto davvero questo scatto? Gli altri si spostano dello stesso intervallo.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    DatePicker("Data", selection: $date, displayedComponents: .date)
                    DatePicker("Ora", selection: $date, displayedComponents: .hourAndMinute)
                }
            }
            Picker("Correggi", selection: $scope) {
                Text("Tutti gli scatti").tag(Scope.all)
                Text("Questo e i successivi").tag(Scope.following)
                if store.selection.count > 1 { Text("Solo i \(store.selection.count) selezionati").tag(Scope.selected) }
            }
            Toggle("Applica anche ai prossimi scatti (finché non regoli l'orologio della Charmera)", isOn: $remember)
            HStack {
                Text("\(targets.count) scatti. I file sulla Charmera non cambiano.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Annulla", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Correggi") {
                    store.shiftDates(of: targets, by: date.timeIntervalSince(reference.date), remember: remember)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(date == reference.date || targets.isEmpty)
            }
        }
        .padding(22).frame(width: 520)
        .onAppear {
            date = reference.date
            if store.selection.count > 1 { scope = .selected }
        }
    }
}

struct SettingsView: View {
    @Environment(Store.self) private var store
    @State private var autoOpen = AutoOpen.isEnabled

    var body: some View {
        @Bindable var store = store
        Form {
            Toggle("Apri Rullino quando collego la Charmera", isOn: $autoOpen)
                .disabled(!AutoOpen.isInstalled)
                .onChange(of: autoOpen) { _, on in
                    guard on != AutoOpen.isEnabled else { return }
                    do { try AutoOpen.set(on) } catch { store.message = error.localizedDescription; autoOpen = AutoOpen.isEnabled }
                }
            if !AutoOpen.isInstalled {
                Text("Sposta Rullino nella cartella Applicazioni per usare questa opzione.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Organizza in sottocartelle", selection: $store.layout) {
                Text("Per mese").tag(FolderLayout.month)
                Text("Per giorno").tag(FolderLayout.day)
                Text("Nessuna").tag(FolderLayout.flat)
            }
            Toggle("Converti i video in MP4", isOn: $store.convertVideos)
            if store.hasClockOffset {
                LabeledContent("Correzione automatica dell'orologio") { Button("Disattiva") { store.clearClockOffset() } }
            }
        }
        .formStyle(.grouped).frame(width: 440).fixedSize(horizontal: false, vertical: true)
    }
}
