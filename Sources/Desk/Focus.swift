import AppKit
import ApplicationServices
import ZyxKit

/// Keeps what the person has in front of them on this Mac: the app, its focused window's title, from when to when,
/// and hands it to kilod (`{"focus": [...]}`), which keeps it for `kilo-day`. It follows events alone: the app that
/// becomes active (`NSWorkspace`), and the focused window and its title changing (an `AXObserver` on the app in
/// front). No screenshot, no keys, nothing inside a window but its title. A title is read only while Kilo.app holds
/// Accessibility, which stickd already needs; without it the app's name alone is kept, and nothing asks for it.
///
/// Time with no input for `away` seconds, sleep, and a locked or switched-out session end the span: nobody was
/// there. Spans wait in memory and go to kilod every few minutes; what is still waiting at quit is kept in the app's
/// cache folder until the next launch sends it.
@MainActor
public final class Focus {
    public static let shared = Focus()

    /// No input for this long: the person left, and the span ended at their last input.
    static let away: Double = 300
    /// A span shorter than this is a pass through on the way to another app.
    static let shortest: Double = 2
    /// The most spans kept while kilod cannot be reached; past it the oldest go.
    static let kept = 2000

    private struct Front {
        var app: String
        var bundle: String?
        var pid: pid_t
        var title: String?
        var start: Double
    }

    private var front: Front?
    private var queue: [FocusSpan] = []
    private var sending = false
    private var lastSent = Date()
    private var gone = false
    private var observer: AXObserver?
    private var watched: (pid: pid_t, window: AXUIElement?)?
    private var started = false
    private var listening = false

    private static var spill: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tw.zyx.app/focus-queue.json")
    }

    /// `defaults write tw.zyx.app focusOff -bool true` turns it off within 20 seconds, and drops what waits.
    static var off: Bool { UserDefaults.standard.bool(forKey: "focusOff") }

    public func start() {
        guard !started, !Self.off else { return }
        started = true
        if let data = try? Data(contentsOf: Self.spill), let spans = try? JSONDecoder().decode([FocusSpan].self, from: data) {
            queue = spans
        }
        try? FileManager.default.removeItem(at: Self.spill)
        listen()
        switched(to: NSWorkspace.shared.frontmostApplication)
    }

    /// The system's notices, registered once: turned off, they come and are ignored.
    private func listen() {
        guard !listening else { return }
        listening = true
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { Focus.shared.switched(to: app) }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willPowerOffNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Focus.shared.left(at: Date().timeIntervalSince1970) }
            }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Focus.shared.back() }
            }
        }
    }

    /// Called on Presence's 20-second timer: whether the person is still here, and sending what waits.
    func tick(idle: Double) {
        if Self.off {
            if started { turnOff() }
            return
        }
        guard started else { return start() }
        let now = Date().timeIntervalSince1970
        if idle >= Self.away {
            if !gone { left(at: now - idle) }
        } else if gone, idle < 30 {
            back()
        }
        if !queue.isEmpty, queue.count >= 100 || Date().timeIntervalSince(lastSent) >= 300 { send() }
    }

    private func turnOff() {
        started = false
        gone = false
        front = nil
        queue = []
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
        watched = nil
        try? FileManager.default.removeItem(at: Self.spill)
    }

    /// Quitting: the span in front ends now, and what was not sent is kept for the next launch.
    public func stop() {
        guard started else { return }
        end(at: Date().timeIntervalSince1970)
        guard !queue.isEmpty, let data = try? JSONEncoder().encode(queue) else { return }
        try? FileManager.default.createDirectory(at: Self.spill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.spill, options: [.atomic, .completeFileProtection])
    }

    private func switched(to app: NSRunningApplication?) {
        guard started, !gone else { return }
        let now = Date().timeIntervalSince1970
        end(at: now)
        guard let app else { return }
        watch(app.processIdentifier)
        front = Front(app: String((app.localizedName ?? app.bundleIdentifier ?? "?").prefix(100)),
                      bundle: app.bundleIdentifier.map { String($0.prefix(200)) }, pid: app.processIdentifier,
                      title: title(), start: now)
    }

    /// The focused window, or its title, changed in the app in front.
    private func retitled() {
        guard started, !gone, let current = front else { return }
        watchTitle(current.pid)
        let now = Date().timeIntervalSince1970
        let new = title()
        guard new != current.title else { return }
        end(at: now)
        front = Front(app: current.app, bundle: current.bundle, pid: current.pid, title: new, start: now)
    }

    private func left(at time: Double) {
        guard started else { return }
        end(at: time)
        gone = true
        send()
    }

    private func back() {
        guard started, gone else { return }
        gone = false
        switched(to: NSWorkspace.shared.frontmostApplication)
    }

    private func end(at time: Double) {
        guard let current = front else { return }
        front = nil
        let stop = max(current.start, time)
        guard stop - current.start >= Self.shortest else { return }
        queue.append(FocusSpan(app: current.app, bundle: current.bundle, title: current.title, start: current.start, end: stop))
        if queue.count > Self.kept { queue.removeFirst(queue.count - Self.kept) }
    }

    private func send() {
        guard !sending, !queue.isEmpty else { return }
        let batch = Array(queue.prefix(200))
        guard let data = try? JSONEncoder().encode(batch), let spans = try? JSONSerialization.jsonObject(with: data) else { return }
        sending = true
        lastSent = Date()
        let host = DeskHost.followed
        Task {
            let answer = await Kilod.ask(host, ["focus": spans])
            sending = false
            guard answer?["ok"] as? Bool == true else { return }
            // Spans that came in while it was sent stay; the ones sent are the first of the queue.
            queue.removeFirst(min(batch.count, queue.count))
            if !queue.isEmpty { send() }
        }
    }

    // MARK: The window in front, through Accessibility

    /// The focused window's title in the app being watched; nil without Accessibility or a window.
    private func title() -> String? {
        guard let window = watched?.window else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else { return nil }
        return FocusSpan.clean(value as? String)
    }

    /// Follows the app with this pid: its focused window changing, and that window's title.
    private func watch(_ pid: pid_t) {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
        watched = nil
        // Never asks: without the grant the app's name alone is kept.
        guard AXIsProcessTrusted() else { return }
        var made: AXObserver?
        let callback: AXObserverCallback = { _, _, _, _ in
            MainActor.assumeIsolated { Focus.shared.retitled() }
        }
        guard AXObserverCreate(pid, callback, &made) == .success, let made else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        AXObserverAddNotification(made, app, kAXFocusedWindowChangedNotification as CFString, nil)
        AXObserverAddNotification(made, app, kAXMainWindowChangedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .defaultMode)
        observer = made
        watched = (pid, nil)
        watchTitle(pid)
    }

    /// Moves the title notification to the window now focused.
    private func watchTitle(_ pid: pid_t) {
        guard let observer, watched?.pid == pid else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        let window: AXUIElement? = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success
            && value.map { CFGetTypeID($0) == AXUIElementGetTypeID() } == true ? (value as! AXUIElement) : nil
        if let old = watched?.window, window.map({ CFEqual($0, old) }) != true {
            AXObserverRemoveNotification(observer, old, kAXTitleChangedNotification as CFString)
        }
        if let window, watched?.window.map({ CFEqual($0, window) }) != true {
            AXObserverAddNotification(observer, window, kAXTitleChangedNotification as CFString, nil)
        }
        watched = (pid, window)
    }
}
