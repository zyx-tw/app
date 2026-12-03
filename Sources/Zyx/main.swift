import AppKit
import Desk
import ServiceManagement
import Stickd
import SwiftUI
import ZyxKit

/// zyx lives in the notch: no menu bar item. Its tools are rows in the
/// island, which opens on a click; see `Island`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let dopamine = DopamineModel()
    private let stick = StickModel()
    private(set) var island: Island?
    private let pusher = Pusher()
    private lazy var remote = Remote(pusher: pusher)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Open at login, once: turning it off in System Settings sticks.
        let offered = "launchAtLoginOffered"
        if !UserDefaults.standard.bool(forKey: offered), Bundle.main.bundleURL.pathExtension == "app" {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: offered)
        }
        island = Island(dopamine: dopamine, stick: stick)
        // The phone's Live Activity follows the sessions the island reads each second.
        island?.onSessions = { [pusher] in pusher.tick($0) }
        // stick's desktop daemon: agents drive this Mac through it, and the
        // island peeks while they do.
        stickdIdentify { port in
            Peer.session(fromPort: port, sessions: Agent.load().map(\.pid))
        }
        stickdObserve { command, session in
            MainActor.assumeIsolated {
                (NSApp.delegate as? AppDelegate)?.island?.agentActed(command, session: session)
            }
        }
        startStickd()
        // The phone's remote: the sessions, over the tailnet only.
        remote.start()
        // `ZYX_OPEN_DESK=1` opens Desk at launch, for checks.
        if ProcessInfo.processInfo.environment["ZYX_OPEN_DESK"] == "1" { openDesk() }
    }

    /// Opening zyx again (Spotlight, Finder) shows Desk.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openDesk()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if #available(macOS 26, *) { DeskWindow.shared.stop() }
    }

    /// `zyx://done?…` from the Claude Code Stop hook.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let notice = Notice(url: url) { island?.show(notice) }
        }
    }
}

/// Desk, the window onto Claude Code sessions, on macOS 26 and later.
@MainActor
func openDesk() {
    if #available(macOS 26, *) { DeskWindow.shared.show() }
}

/// The Stick row: on while agents may drive this Mac, off when paused (the
/// same switch as Ctrl+Option+F12).
@MainActor
@Observable
final class StickModel {
    var on = true

    func refresh() {
        on = !stickdIsPaused()
    }

    func set(_ value: Bool) {
        stickdSetPaused(!value)
        refresh()
    }
}

@MainActor
@Observable
final class DopamineModel {
    /// The system setting as last read; nil until read, or when unreadable.
    var on: Bool?
    var busy = false
    var error: String?

    func refresh() {
        on = Dopamine.isOn()
    }

    func set(_ value: Bool) {
        busy = true
        error = nil
        Task {
            let failure: String? = await Task.detached {
                do { try Dopamine.set(value); return nil } catch { return error.localizedDescription }
            }.value
            error = failure
            busy = false
            refresh()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
