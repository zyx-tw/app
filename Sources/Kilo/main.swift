import AppKit
import Desk

/// kilo on the Mac: Desk's window onto the tabs kilod keeps on kilo, the same ones the phone's kilo app shows. A tab
/// follows its session through kilod's socket over ssh. Closing a tab closes it everywhere; quitting leaves the
/// tabs and their sessions running there.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `ZYX_KILO_HOST` names another ssh alias, for checks.
        DeskHost.followed = ProcessInfo.processInfo.environment["ZYX_KILO_HOST"] ?? "kilo"
        DeskHost.name = "kilo"
        show()
    }

    /// The Dock icon, or opening kilo again, shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if #available(macOS 26, *) { DeskWindow.shared.stop() }
    }

    private func show() {
        if #available(macOS 26, *) { DeskWindow.shared.show() }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
