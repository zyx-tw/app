import AppKit
import CoreGraphics

/// Tells kilod whether the person is at this Mac, so a message of Kilo's shows here and does not also go to the
/// iPhone (kilod's `PushRules`). It reports every 20 seconds and on each change of the window or tab in front: the seconds
/// since the last input of a person, and whether Kilo's window is in front on home's tab. Asleep or quit, it stops, and kilod
/// forgets it within a minute; going to sleep or quitting says so at once.
@MainActor
public final class Presence {
    public static let shared = Presence()
    private var timer: Timer?
    private var sent: (idle: Bool, front: Bool)?
    private var lastSent = Date.distantPast
    private var activity: NSObjectProtocol?

    public func start() {
        guard timer == nil else { return }
        // App Nap stretches a timer in an app that is not in front past the report's 60 second life: kilod would
        // forget the person at the Mac exactly while Kilo sits behind other windows. Sleep is still allowed.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Tells kilod whether the person is at this Mac")
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
            MainActor.assumeIsolated { Presence.shared.report(force: true) }
        }
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Presence.shared.report(force: false) }
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Presence.shared.gone() }
            }
        }
        report(force: true)
    }

    /// Seconds since the person last used a keyboard, mouse or trackpad. The HID system's count: the events stickd
    /// posts for an agent driving this Mac are not the person's.
    static var idle: Double {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: UInt32.max)!)
    }

    /// Whether the tab on screen is home's, set by the tabs. Another tab in front is no seeing home's message: the
    /// app is active, so its notice is not shown either.
    var homeShown: () -> Bool = { false }

    /// Kilo's window is the one in front with home's tab on screen: what comes into home is seen.
    var front: Bool {
        NSApp.isActive && NSApp.keyWindow?.title == "Desk" && NSApp.keyWindow?.isVisible == true && homeShown()
    }

    /// Sends a report: on the timer always, on a change only when the window in front changed.
    func report(force: Bool) {
        let idle = Self.idle, front = self.front
        let now = (idle: idle < 30, front: front)
        guard force || sent.map({ $0.front != now.front }) ?? true else { return }
        sent = now
        lastSent = Date()
        let host = DeskHost.followed
        Task.detached { _ = await Kilod.ask(host, ["presence": ["idle": idle, "front": front]]) }
    }

    /// Asleep, or quitting: kilod sends what it held to the iPhone at once.
    public func gone() {
        sent = nil
        let host = DeskHost.followed
        Task.detached { _ = await Kilod.ask(host, ["presence": ["gone": true]]) }
    }
}
