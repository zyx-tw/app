import AppKit
import Desk
import ServiceManagement
import Stickd
import ZyxKit

/// zyx on the Mac: Desk's window onto the tabs kilod keeps on kilo. The first tab is always the home conversation, the
/// one the zyx iPhone app opens, named Kilo, and it cannot be closed. A tab follows its session through kilod's socket
/// over ssh. Closing a tab closes it everywhere; quitting leaves the tabs and their sessions running there.
///
/// zyx also keeps this Mac's own switches: Stick (stickd, which lets agents click and type here) and Dopamine (the
/// Mac stays awake with the lid closed). Both are in the zyx menu and the Dock menu.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let switches = Switches()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `ZYX_KILO_HOST` names another ssh alias, for checks.
        DeskHost.followed = ProcessInfo.processInfo.environment["ZYX_KILO_HOST"] ?? "kilo"
        DeskHost.name = "Kilo"
        DeskHost.homeTab = "Kilo"
        DeskHost.appItems = switches.items()
        fromKilo()
        // Open at login, once: stickd lives in this process, and turning it off in System Settings sticks. A login
        // item still on is registered again at every launch, so it follows the app to its path (zyx.app became
        // Kilo.app). The key is new with the name zyx: the island that once had this bundle id left
        // `launchAtLoginOffered` set.
        let offered = "loginItemOffered"
        if Bundle.main.bundleURL.pathExtension == "app",
           !UserDefaults.standard.bool(forKey: offered) || SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: offered)
        }
        // stick's desktop daemon: agents drive this Mac through it.
        startStickd()
        show()
        // Tells kilod whether the person is here, so Kilo's messages show on this Mac and not also on the iPhone.
        Presence.shared.start()
        // What the person has in front on this Mac, for Kilo's day timeline (`kilo-day`): kept on kilo alone.
        Focus.shared.start()
    }

    /// The Dock icon, or opening zyx again, shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        switches.items().forEach(menu.addItem)
        return menu
    }

    func applicationWillTerminate(_ notification: Notification) {
        if #available(macOS 26, *) { DeskWindow.shared.stop() }
        Presence.shared.gone()
        Focus.shared.stop()
    }

    /// This app was kilo.app, `tw.zyx.kilo`: its text size, theme and the tab on screen come over once.
    private func fromKilo() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "kilo.migrated") else { return }
        defaults.set(true, forKey: "kilo.migrated")
        guard let old = UserDefaults(suiteName: "tw.zyx.kilo") else { return }
        for key in ["desk.textSize", "desk.theme", "desk.tabs.followed"] {
            if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
        }
    }

    private func show() {
        if #available(macOS 26, *) { DeskWindow.shared.show() }
    }
}

/// The Stick and Dopamine menu items. Each shows a check while it is on, read from the system when the menu opens.
@MainActor
final class Switches: NSObject, NSMenuItemValidation {
    /// Dopamine's last error, shown in its item until a switch works.
    private var failure: String?
    private var busy = false

    func items() -> [NSMenuItem] {
        [item("Stick", #selector(stick)), item("Dopamine", #selector(dopamine))]
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(stick):
            item.state = stickdIsPaused() ? .off : .on
            item.toolTip = "On: agents may click and type on this Mac (Ctrl+Option+F12 pauses them)."
            return true
        case #selector(dopamine):
            item.state = Dopamine.isOn() == true ? .on : .off
            item.toolTip = failure ?? "On: the Mac stays awake with the lid closed."
            return !busy
        default:
            return true
        }
    }

    @objc private func stick() {
        stickdSetPaused(!stickdIsPaused())
    }

    @objc private func dopamine() {
        let next = Dopamine.isOn() != true
        busy = true
        Task {
            let error: String? = await Task.detached {
                do { try Dopamine.set(next); return nil } catch { return error.localizedDescription }
            }.value
            failure = error
            busy = false
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
