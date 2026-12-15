import AppKit
import RullinoCore

/// Opens the app when the camera is plugged in, without leaving anything
/// running: launchd starts a short check each time a disk is mounted.
enum AutoOpen {
    static let flag = "--check-camera"
    static let label = "app.rullino.auto-open"
    private static let plist = URL.libraryDirectory.appending(path: "LaunchAgents/\(label).plist")
    private static let decidedKey = "autoOpenDecided"

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plist.path) }
    static var isInstalled: Bool { Bundle.main.bundlePath.contains("/Applications/") }

    /// Only from Applications: a copy run from elsewhere may disappear.
    static func enableOnFirstRun() {
        guard isInstalled, !UserDefaults.standard.bool(forKey: decidedKey) else { return }
        try? set(true)
    }

    static func set(_ on: Bool) throws {
        UserDefaults.standard.set(true, forKey: decidedKey)
        launchctl("bootout", "gui/\(getuid())/\(label)")
        guard on else {
            if isEnabled { try FileManager.default.removeItem(at: plist) }
            return
        }
        let job: [String: Any] = [
            "Label": label,
            "ProgramArguments": [Bundle.main.executablePath ?? "", flag],
            "StartOnMount": true,
            "AssociatedBundleIdentifiers": [Bundle.main.bundleIdentifier ?? ""],
        ]
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plist, options: .atomic)
        launchctl("bootstrap", "gui/\(getuid())", plist.path)
    }

    private static func launchctl(_ arguments: String...) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    static func openIfCameraPresent() {
        for _ in 0..<5 {
            if MediaScanner.findCamera() != nil {
                let done = DispatchSemaphore(value: 0)
                let configuration = NSWorkspace.OpenConfiguration()
                // This check shares the app's bundle, so ask for a real instance
                // unless one with a window is already running.
                let me = ProcessInfo.processInfo.processIdentifier
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                    .first { $0.processIdentifier != me && $0.activationPolicy == .regular }
                if let running { running.activate(); return }
                configuration.createsNewApplicationInstance = true
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in done.signal() }
                _ = done.wait(timeout: .now() + 10)
                return
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
