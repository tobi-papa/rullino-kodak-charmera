import AppKit
import RullinoCore
import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains(AutoOpen.flag) {
            AutoOpen.openIfCameraPresent()
        } else {
            RullinoApp.main()
        }
    }
}

struct RullinoApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var store = Store.shared

    var body: some Scene {
        Window("Rullino", id: "main") {
            ContentView()
                .environment(store)
                .frame(minWidth: 820, minHeight: 560)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1180, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Importa") { store.startImport() }
                    .keyboardShortcut("i").disabled(store.toImport.isEmpty || store.isImporting)
                Button("Aggiorna") { store.refresh() }.keyboardShortcut("r")
                Divider()
                DeleteButtons(targets: store.selected)
                Divider()
                Button("Espelli Charmera") { store.eject() }
                    .keyboardShortcut("e").disabled(store.camera == nil || store.isImporting)
            }
        }
        Settings { SettingsView().environment(store) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        AutoOpen.enableOnFirstRun()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Store.shared.isImporting else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Importazione in corso")
        alert.informativeText = String(localized: "Se esci ora, gli scatti rimanenti resteranno sulla Charmera e potrai importarli dopo.")
        alert.addButton(withTitle: String(localized: "Continua a importare"))
        alert.addButton(withTitle: String(localized: "Esci"))
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}
