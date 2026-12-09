import AppKit
import SwiftUI
import ZyxKit

/// The open sessions, one per tab, and the one on screen.
@available(macOS 26, *)
@MainActor @Observable
final class Tabs {
    private(set) var sessions: [Session]
    private(set) var selected = 0
    var current: Session? { sessions.indices.contains(selected) ? sessions[selected] : nil }

    /// Asks the conversation on screen to open its find bar (⌘F).
    var find = 0

    /// Where the open tabs are kept for the next launch; `ZYX_DESK_STATE` names another key, for checks.
    private let key = ProcessInfo.processInfo.environment["ZYX_DESK_STATE"] ?? "desk.tabs"
    /// A launch for a check (`ZYX_DESK_PROMPT`, `ZYX_DESK_RESUME`, `ZYX_DESK_TABS`, `ZYX_DESK_DRAFT`) neither
    /// reopens the last tabs nor replaces them.
    private let remembers: Bool

    init() {
        let env = ProcessInfo.processInfo.environment
        // For checks without typing: `ZYX_DESK_PROMPT` is typed into the first tab (ChatView.launch),
        // `ZYX_DESK_RESUME` continues a conversation there, and `ZYX_DESK_TABS` opens more tabs.
        remembers = ["ZYX_DESK_PROMPT", "ZYX_DESK_RESUME", "ZYX_DESK_TABS", "ZYX_DESK_DRAFT"].allSatisfy { env[$0] == nil }
        // kilod keeps the tabs of a host Desk follows: they come from it (`start`), not from here.
        let saved = remembers && DeskHost.followed == nil ? UserDefaults.standard.array(forKey: key) as? [[String: String]] ?? [] : []
        if DeskHost.followed != nil, remembers {
            sessions = []
            shown = UserDefaults.standard.string(forKey: key + ".followed")
        } else if !saved.isEmpty {
            // The tabs open when Desk last closed, each continuing its conversation.
            sessions = saved.map { tab in
                let id = tab["id"] ?? ""
                return Session(folder: tab["folder"], resume: id.isEmpty ? nil : id, named: tab["name"],
                               asleep: DeskHost.followed != nil)
            }
            selected = min(max(0, UserDefaults.standard.integer(forKey: key + ".selected")), sessions.count - 1)
        } else {
            let count = max(1, Int(env["ZYX_DESK_TABS"] ?? "") ?? 1)
            sessions = (0..<count).map { Session(resume: $0 == 0 ? env["ZYX_DESK_RESUME"] : nil) }
        }
        Session.watch = { [weak self] session, event in self?.heard(event, from: session) }
        Notifier.shared.show = { [weak self] id in
            DeskWindow.shared.show()
            guard let self, let i = sessions.firstIndex(where: { $0.id.uuidString == id }) else { return }
            select(i)
        }
    }

    /// Remembers the open tabs: each one's conversation and folder, and which is on screen.
    func save() {
        guard remembers else { return }
        // A host's tabs are kilod's to keep: only the one on screen here is remembered.
        if DeskHost.followed != nil {
            UserDefaults.standard.set(current?.sessionID, forKey: key + ".followed")
            return
        }
        let tabs = sessions.map { ["id": $0.sessionID.isEmpty ? $0.resume ?? "" : $0.sessionID, "folder": $0.folder, "name": $0.title] }
        UserDefaults.standard.set(tabs, forKey: key)
        UserDefaults.standard.set(selected, forKey: key + ".selected")
    }

    /// A tab finished or asks: a notice, unless the person is looking at that tab.
    private func heard(_ event: Session.Event, from session: Session) {
        if event == .moved { save(); return }
        guard !(NSApp.isActive && current === session) else { return }
        switch event {
        case .done:
            let reply = session.rows.last(where: { $0.kind == .claude })?.text ?? ""
            let line = reply.split(separator: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            Notifier.shared.post(tab: session.id.uuidString, title: session.title, body: line.map(String.init) ?? "Done.")
        case .ask:
            guard let ask = session.ask else { return }
            let body = ask.form.map { $0.questions.map(\.question).joined(separator: " ") }
                ?? "Claude asks to use \(ask.tool): \(ask.summary)"
            Notifier.shared.post(tab: session.id.uuidString, title: session.title, body: body)
        case .moved: break
        }
    }

    func start() {
        guard let host = DeskHost.followed, remembers else { return sessions.forEach { $0.start() } }
        let watch = TabWatch(host: host) { [weak self] tabs, running in self?.heard(tabs, running: running) }
        self.watch = watch
        watch.start()
        findHome()
        Task { [weak self] in
            while let self, self.watch != nil {
                self.restQuiet()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// How long a tab off screen stays followed with nothing under way before it rests.
    private static let rest: TimeInterval = 60
    /// How many tabs off screen keep their rows while they rest.
    private static let kept = 3

    /// Lets the tabs off screen that have been quiet a while rest: their connections and rows go until they are
    /// shown again, or kilod says something is under way there.
    private func restQuiet() {
        let now = Date()
        // The tabs shown last, besides the one on screen, keep their rows: going back to them shows them at once.
        let kept = Set(sessions.filter { $0 !== current }.sorted { $0.shownAt > $1.shownAt }.prefix(Self.kept).map(\.id))
        for session in sessions where session !== current {
            let keep = kept.contains(session.id)
            if session.resting { session.rest(keep: keep); continue }
            guard session.quiet else { session.quietSince = nil; continue }
            guard let since = session.quietSince else { session.quietSince = now; continue }
            if now.timeIntervalSince(since) >= Self.rest { session.rest(keep: keep) }
        }
    }
    func stopAll() {
        watch?.stop()
        watch = nil
        sessions.forEach { $0.stop() }
        Tunnel.closeAll()
    }

    // MARK: A host's tabs

    /// kilod's tabs, while Desk shows a host's.
    private var watch: TabWatch?
    /// The tab to show once kilod lists it: the one on screen when Desk last closed.
    private var shown: String?
    /// Tabs made here that kilod has not listed yet, and tabs closed here that it still lists: a listing that crossed
    /// the change on the way does not undo it.
    private var made: Set<String> = []
    private var closing: Set<String> = []
    private var creating = false
    /// The home conversation's id, as kilod last named it; nil until it answers, or when this app has no home tab.
    private var homeID: String?
    private var findingHome = false
    /// The home tab was asked to move to the front of kilod's list, and its next list has not shown it there yet.
    private var movingHome = false

    /// Asks kilod which conversation is home, which also opens its tab there. Asked again when its id leaves the list
    /// (a `/clear` moves it to a new one).
    private func findHome() {
        guard DeskHost.homeTab != nil, let host = DeskHost.followed, !findingHome else { return }
        findingHome = true
        Task {
            let id = await Kilod.home(host)
            findingHome = false
            guard let id else {
                // kilod did not answer: asked again a little later.
                try? await Task.sleep(for: .seconds(5))
                return findHome()
            }
            homeID = id
            watch?.refresh()
        }
    }

    /// The home tab first, the others in kilod's order. kilod keeps it first too, so a drag counts places as kilod does.
    private func pinHome(_ listed: [RemoteSession], into next: inout [Session]) {
        guard DeskHost.homeTab != nil else { return }
        guard let homeID, listed.contains(where: { $0.id == homeID }) else {
            // Home's id is not listed (not known yet, or moved by a /clear): the tabs keep their marks until kilod names it.
            findHome()
            if let i = next.firstIndex(where: \.home), i > 0 { next.insert(next.remove(at: i), at: 0) }
            return
        }
        for session in next { session.home = session.sessionID == homeID }
        if let i = next.firstIndex(where: \.home), i > 0 { next.insert(next.remove(at: i), at: 0) }
        if listed.first?.id == homeID { movingHome = false; return }
        guard !movingHome, let host = DeskHost.followed else { return }
        movingHome = true
        Task { if await !Kilod.move(homeID, to: 0, on: host) { movingHome = false } }
    }

    /// Shows kilod's tabs as they are now, in its order. A tab already here keeps its session; a tab kilod no longer
    /// lists goes, wherever it was closed. One that runs is followed at once, for its notices; the others when
    /// their tab is first shown.
    private func heard(_ listed: [RemoteSession], running: Set<String>) {
        let ids = Set(listed.map(\.id))
        made.subtract(ids)
        closing.formIntersection(ids)
        let on = current
        var next: [Session] = []
        for one in listed where !closing.contains(one.id) {
            if let kept = sessions.first(where: { $0.sessionID == one.id }) {
                // A rename on another client, or a first message that named it, shows here too.
                if kept.named != one.name { kept.named = one.name }
                next.append(kept)
            } else {
                next.append(Session(resume: one.id, named: one.name, asleep: !running.contains(one.id)))
            }
        }
        next += sessions.filter { made.contains($0.sessionID) }
        pinHome(listed, into: &next)
        for gone in sessions where !next.contains(where: { $0 === gone }) { gone.stop() }
        withAnimation(.snappy) {
            sessions = next
            if let want = shown, let i = next.firstIndex(where: { $0.sessionID == want }) {
                selected = i
                shown = nil
            } else if let on, let i = next.firstIndex(where: { $0 === on }) {
                selected = i
            } else {
                selected = min(selected, max(0, next.count - 1))
            }
        }
        // A tab with something under way is followed at once, for its notices; the others when they are shown.
        for one in listed where one.working || one.waiting || one.background {
            sessions.first { $0.sessionID == one.id }?.wake()
        }
        // There is always a tab to type in.
        if sessions.isEmpty { open() } else { current?.wake() }
        save()
    }

    /// Shows a tab kilod made or opened, unless it is already here.
    private func add(_ id: String, named name: String? = nil) {
        if let i = sessions.firstIndex(where: { $0.sessionID == id }) { return select(i) }
        made.insert(id)
        let session = Session(resume: id, named: name)
        withAnimation(.snappy) {
            sessions.append(session)
            selected = sessions.count - 1
        }
        session.start()
        save()
    }

    func open(_ session: Session = Session()) {
        if session.follows {
            // kilod makes the tab, for every client: Desk shows it once it has an id.
            if let id = session.resume {
                if let i = sessions.firstIndex(where: { $0.sessionID == id }) { return select(i) }
                Task { if await Kilod.open(id, on: session.host) { add(id) } }
                return
            }
            guard !creating else { return }
            creating = true
            Task {
                if let id = await Kilod.create(session.host) { add(id) }
                creating = false
            }
            return
        }
        withAnimation(.snappy) {
            sessions.append(session)
            selected = sessions.count - 1
        }
        session.start()
        save()
    }

    /// ⌘W asks first, as a sheet on the window: a key pressed by mistake must not end a conversation. Return closes.
    func confirmClose(_ session: Session) {
        guard !session.home else { return }
        guard let window = NSApp.keyWindow else { return close(session) }
        let alert = NSAlert()
        alert.messageText = "Close \u{201C}\(session.title)\u{201D}?"
        alert.informativeText = session.working || !session.tasks.isEmpty
            ? "Claude is still working in this tab. Closing it stops that work."
            : "Its Claude Code stops. /resume brings the conversation back."
        alert.addButton(withTitle: "Close Tab")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            if answer == .alertFirstButtonReturn { self?.close(session) }
        }
    }

    func close(_ session: Session) {
        // The home tab stays.
        guard !session.home else { return }
        // A host's tab closes there, for every client; the last one gives way to a new one.
        if session.follows, !session.sessionID.isEmpty {
            let id = session.sessionID
            closing.insert(id)
            made.remove(id)
            session.stop()
            if let i = sessions.firstIndex(where: { $0 === session }) {
                withAnimation(.snappy) {
                    sessions.remove(at: i)
                    if selected >= i, selected > 0 { selected -= 1 }
                }
            }
            Task {
                // kilod did not take it: the tab comes back with the next list, which a new watch brings at once.
                guard await !Kilod.close(id, on: session.host) else { return }
                closing.remove(id)
                watch?.refresh()
            }
            if sessions.isEmpty { open() } else { current?.wake() }
            save()
            return
        }
        guard sessions.count > 1, let i = sessions.firstIndex(where: { $0.id == session.id }) else {
            NSApp.keyWindow?.performClose(nil)
            return
        }
        session.stop()
        withAnimation(.snappy) {
            sessions.remove(at: i)
            if selected >= i, selected > 0 { selected -= 1 }
        }
        current?.wake()
        save()
    }

    /// Puts a new session in another's place, in the same tab.
    func replace(_ old: Session, with new: Session) {
        guard let i = sessions.firstIndex(where: { $0.id == old.id }) else { return }
        old.stop()
        // The home tab stays home through a /clear or a rewind; kilod's next list names its id.
        new.home = old.home
        sessions[i] = new
        new.start()
        save()
    }

    /// Moves a tab to where another one is, by drag: on a host, every client shows the new order.
    func move(_ id: UUID, to place: Int) {
        guard let from = sessions.firstIndex(where: { $0.id == id }), sessions.indices.contains(place), from != place else { return }
        // Nothing moves the home tab, or takes its place at the front.
        if sessions[from].home || sessions[place].home { return }
        let on = current
        withAnimation(.snappy) {
            let moved = sessions.remove(at: from)
            sessions.insert(moved, at: place)
            if let on, let i = sessions.firstIndex(where: { $0 === on }) { selected = i }
        }
        let session = sessions[place]
        if session.follows, !session.sessionID.isEmpty {
            let target = sessions[..<place].filter { $0.follows && !$0.sessionID.isEmpty }.count
            Task {
                // kilod did not take it: its next list puts the tabs back.
                if await !Kilod.move(session.sessionID, to: target, on: session.host) { watch?.refresh() }
            }
        }
        save()
    }

    func select(_ i: Int) {
        guard sessions.indices.contains(i) else { return }
        withAnimation(.snappy(duration: 0.15)) { selected = i }
        sessions[i].wake()
        Notifier.shared.clear(tab: sessions[i].id.uuidString)
        save()
    }

    /// Control-Tab and Control-Shift-Tab step through the tabs, as in Safari and Terminal. The menu shows ⌘⇧] and ⌘⇧[;
    /// these work beside them, before the text field can take the key.
    func watchKeys() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // zyx's other windows, the island's, keep their keys.
            guard MainActor.assumeIsolated({ event.window?.title == DeskWindow.title }) else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // ⌘V with a screenshot or files copied in Finder attaches them to the message; text pastes as text.
            // The key's code, not its letter: with Zhuyin or another input method the letter is the method's own.
            if mods == .command, event.keyCode == 9 {
                let taken = MainActor.assumeIsolated { () -> Bool in
                    guard let session = self?.current, !session.ended else { return false }
                    let found = Attachment.fromPasteboard()
                    session.attached += found
                    return !found.isEmpty
                }
                if taken { return nil }
            }
            // Under such an input method the menu misses ⌘A, ⌘C, ⌘V, ⌘X and ⌘Z: send them as the menu would.
            if mods == .command || mods == [.command, .shift] && event.keyCode == 6,
               let letter = Self.editKeys[event.keyCode], event.charactersIgnoringModifiers?.lowercased() != letter.key {
                let action = mods.contains(.shift) && letter.key == "z" ? Selector(("redo:")) : letter.action
                if MainActor.assumeIsolated({ NSApp.sendAction(action, to: nil, from: nil) }) { return nil }
            }
            guard event.keyCode == 48, mods.contains(.control), !mods.contains(.command) else { return event }
            MainActor.assumeIsolated { self?.step(mods.contains(.shift) ? -1 : 1) }
            return nil
        }
    }

    /// The edit keys by key code, on a US layout: what each one's letter is and what it does.
    private static let editKeys: [UInt16: (key: String, action: Selector)] = [
        0: ("a", #selector(NSText.selectAll(_:))), 6: ("z", Selector(("undo:"))),
        7: ("x", #selector(NSText.cut(_:))), 8: ("c", #selector(NSText.copy(_:))), 9: ("v", #selector(NSText.paste(_:))),
    ]

    func step(_ by: Int) {
        guard !sessions.isEmpty else { return }
        select((selected + by + sessions.count) % sessions.count)
    }
}

/// The text size the window reads in, which View > Zoom changes.
extension EnvironmentValues {
    @Entry var textSize: CGFloat = Mono.size
}

/// Desk: one window of Claude Code sessions that run on another machine, one tab each. zyx opens it from the
/// island; closing it hides it and the sessions go on, so their notices still come. Quitting zyx stops them.
@available(macOS 26, *)
@MainActor
public final class DeskWindow: NSObject, NSWindowDelegate {
    public static let shared = DeskWindow()
    private var window: NSWindow?
    private var tabs: Tabs?

    /// Shows the window, made on first use: the tabs open when Desk last closed come back then.
    public func show() {
        if window == nil { build() }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Stops every session, for when zyx quits.
    public func stop() { tabs?.stopAll() }

    private func build() {
        Self.migrate()
        let tabs = Tabs()
        self.tabs = tabs
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = Self.title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // See-through before it is first shown: set later, the window keeps the square bottom corners of an opaque
        // shape it was first drawn with (12-09).
        window.isOpaque = false
        window.backgroundColor = .clear
        // An empty toolbar gives the title bar Safari's height and the system's toolbar-sized buttons.
        window.toolbar = NSToolbar(identifier: "Desk")
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 480)
        window.contentView = NSHostingView(rootView: DeskRoot(tabs: tabs))
        window.delegate = self
        if !window.setFrameUsingName("Desk") { window.center() }
        window.setFrameAutosaveName("Desk")
        self.window = window
        NSApp.mainMenu = DeskMenu.make(tabs: tabs)
        tabs.start()
        tabs.watchKeys()
        Notifier.shared.start()
    }

    /// The window's title, which no one sees: the key monitor knows Desk's keys by it.
    static let title = "Desk"

    /// The close button hides the window; the sessions go on.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        // zyx goes back to the island alone; an app that is only this window keeps its Dock icon.
        if DeskHost.followed == nil { NSApp.setActivationPolicy(.accessory) }
        return false
    }

    /// Desk once ran on its own, as `tw.zyx.desk`: its tabs, text size and theme come over once.
    private static func migrate() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "desk.migrated") else { return }
        defaults.set(true, forKey: "desk.migrated")
        guard let old = UserDefaults(suiteName: "tw.zyx.desk") else { return }
        for (from, to) in [("tabs", "desk.tabs"), ("tabs.selected", "desk.tabs.selected"),
                           ("textSize", "desk.textSize"), ("theme", "desk.theme")] {
            if let value = old.object(forKey: from), defaults.object(forKey: to) == nil { defaults.set(value, forKey: to) }
        }
    }
}

/// The window's content: the conversation on screen, under the tab row.
@available(macOS 26, *)
struct DeskRoot: View {
    let tabs: Tabs
    /// Where the window's close, minimize and zoom buttons are, from its top-left corner.
    @State private var lights = CGRect(x: 14, y: 12, width: 52, height: 14)
    @AppStorage("desk.textSize") private var textSize = Double(Mono.size)
    /// System, light or dark, as /theme sets it.
    @AppStorage("desk.theme") private var theme = "system"

    var body: some View {
        ZStack {
            if let session = tabs.current {
                ChatView(session: session, tabs: tabs, top: AnyView(tabRow)).id(session.id)
            } else {
                // Until kilod tells the tabs: the zyx mark breathing, gone once the first tab is there.
                Breathing().transition(.opacity)
            }
        }
        .animation(.smooth, value: tabs.current == nil)
        .font(Mono.font(textSize))
        .environment(\.textSize, textSize)
        .lineSpacing(textSize * 0.3)
        .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
        .frame(minWidth: 640, minHeight: 480)
        .background(WindowGlass().ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
    }

    /// The sessions as tabs that share the row, and a "+" at the end for a new one, beside the window's own buttons
    /// and on their center line, as Safari's compact tabs are.
    private var tabRow: some View {
        let row = max(lights.midY * 2, tab + 2 * edge)
        return GlassEffectContainer(spacing: 6) { HStack(spacing: 6) {
            ForEach(Array(tabs.sessions.enumerated()), id: \.element.id) { i, session in
                Tab(session: session, selected: i == tabs.selected,
                    closable: !session.home && (session.follows || tabs.sessions.count > 1)) {
                    tabs.select(i)
                } close: {
                    tabs.close(session)
                }
                .transition(.asymmetric(insertion: .scale(scale: 0.6, anchor: .trailing).combined(with: .opacity),
                                        removal: .scale(scale: 0.6).combined(with: .opacity)))
                // A tab dragged onto another takes its place.
                .draggable(session.id.uuidString)
                .dropDestination(for: String.self) { dropped, _ in
                    guard let id = dropped.first.flatMap(UUID.init(uuidString:)) else { return false }
                    tabs.move(id, to: i)
                    return true
                }
            }
            Button { tabs.open() } label: {
                Image(systemName: "plus").font(.system(size: 16, weight: .medium))
                    .frame(width: tab, height: tab).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .help("New Tab (⌘T)")
        } }
        .font(.system(size: 13))
        .padding(.leading, lights.maxX + edge)
        .padding(.trailing, edge)
        .frame(height: row)
        .background(TitleBar(lights: $lights))
    }
}

/// The menu bar while Desk is in front: zyx has none of its own. Edit gives the text fields copy and paste.
@available(macOS 26, *)
@MainActor
enum DeskMenu {
    static func make(tabs: Tabs) -> NSMenu {
        let size = "desk.textSize"
        func zoom(_ by: Double?) {
            let now = UserDefaults.standard.object(forKey: size) as? Double ?? Double(Mono.size)
            UserDefaults.standard.set(by.map { min(max(now + $0, 9), 28) } ?? Double(Mono.size), forKey: size)
        }
        let main = NSMenu()
        let name = DeskHost.name
        main.addItem(submenu(name, [
            item("Hide \(name)", "h") { NSApp.hide(nil) },
            .separator(),
        ] + (DeskHost.appItems.isEmpty ? [] : DeskHost.appItems + [.separator()]) + [
            item("Quit \(name)", "q") { NSApp.terminate(nil) },
        ]))
        main.addItem(submenu("File", [
            item("New Tab", "t") { tabs.open() },
            item("Close Tab", "w") { tabs.current.map(tabs.confirmClose) },
        ]))
        main.addItem(submenu("Edit", [
            selector("Undo", "z", Selector(("undo:"))),
            selector("Redo", "Z", Selector(("redo:"))),
            .separator(),
            selector("Cut", "x", #selector(NSText.cut(_:))),
            selector("Copy", "c", #selector(NSText.copy(_:))),
            selector("Paste", "v", #selector(NSText.paste(_:))),
            selector("Select All", "a", #selector(NSText.selectAll(_:))),
            .separator(),
            item("Find…", "f") { tabs.find += 1 },
        ]))
        main.addItem(submenu("View", [
            item("Actual Size", "0") { zoom(nil) },
            item("Zoom In", "+") { zoom(1) },
            item("Zoom In", "=") { zoom(1) },
            item("Zoom Out", "-") { zoom(-1) },
        ]))
        // ⌘1 to ⌘8 show that tab, ⌘9 the last one. Typed apart: in one expression the compiler gives up on it.
        let numbered: [NSMenuItem] = (1..<10).map { (n: Int) -> NSMenuItem in
            item("Show Tab \(n)", "\(n)") { tabs.select(n == 9 ? tabs.sessions.count - 1 : n - 1) }
        }
        let steps: [NSMenuItem] = [
            selector("Minimize", "m", #selector(NSWindow.performMiniaturize(_:))),
            .separator(),
            item("Show Previous Tab", "[", [.command, .shift]) { tabs.step(-1) },
            item("Show Next Tab", "]", [.command, .shift]) { tabs.step(1) },
        ]
        let window = submenu("Window", steps + numbered)
        main.addItem(window)
        NSApp.windowsMenu = window.submenu
        return main
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        holder.submenu = menu
        return holder
    }

    private static func selector(_ title: String, _ key: String, _ action: Selector) -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }

    private static func item(_ title: String, _ key: String, _ mods: NSEvent.ModifierFlags = .command,
                             _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(Action.run), keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        let action = Action(run)
        item.target = action
        item.representedObject = action
        return item
    }

    /// A menu item's action as a closure; the item keeps it alive.
    @MainActor
    final class Action: NSObject {
        let block: @MainActor () -> Void
        init(_ block: @escaping @MainActor () -> Void) { self.block = block }
        @objc func run() { block() }
    }
}

/// One session's tab: its folder, its machine and whether Claude is working.
@available(macOS 26, *)
struct Tab: View {
    let session: Session
    let selected: Bool
    let closable: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            if session.working { ProgressView().controlSize(.mini) }
            // The turn is done, but it waits on work in the background.
            else if !session.tasks.isEmpty, !session.ended { Image(systemName: "hourglass").font(.caption).foregroundStyle(.green) }
            else { Circle().fill(session.ended || session.asleep ? Color.secondary : .green).frame(width: 6, height: 6) }
            Text(session.title).lineLimit(1)
                .contentTransition(.opacity)
                .animation(.smooth, value: session.title)
            Spacer(minLength: 0)
            // The work running in the background: a click shows it.
            if !session.tasks.isEmpty {
                Button {
                    select()
                    session.tasksAsked += 1
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(.green).frame(width: 6, height: 6)
                        Text("\(session.tasks.count)").monospacedDigit()
                    }
                }
                .buttonStyle(.plain)
                .help("\(session.tasks.count) running in the background")
                .transition(.opacity)
            }
            // The tab on screen always shows how to close it; the others on hover, as in Safari.
            if closable && (hover || selected) {
                Button(action: close) {
                    Image(systemName: "xmark").font(.caption.weight(.semibold))
                        .frame(width: 18, height: 18)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Close Tab")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: tab, maxHeight: tab)
        .contentShape(.capsule)
        .glassEffect(selected ? .regular.tint(.white.opacity(0.08)).interactive() : .regular.interactive(), in: .capsule)
        .opacity(selected ? 1 : 0.7)
        .onTapGesture(perform: select)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help(session.model.isEmpty ? session.place : "\(session.place), \(session.model)")
    }
}

/// Reads where the window's close, minimize and zoom buttons are: the system places them, and the tab row follows.
struct TitleBar: NSViewRepresentable {
    @Binding var lights: CGRect

    final class Probe: NSView {
        var report: (CGRect) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            guard let window else { return }
            let names: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification,
                                              NSWindow.didExitFullScreenNotification, NSWindow.didEnterFullScreenNotification]
            observers = names.map {
                NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.measure() }
                }
            }
            DispatchQueue.main.async { self.measure() }
        }

        func measure() {
            guard let window, let close = window.standardWindowButton(.closeButton),
                  let zoom = window.standardWindowButton(.zoomButton) else { return }
            let frame = close.convert(close.bounds, to: nil).union(zoom.convert(zoom.bounds, to: nil))
            let height = window.contentView?.frame.height ?? window.frame.height
            // In full screen the buttons hide with the menu bar: the row starts at the edge.
            let shown = !window.styleMask.contains(.fullScreen)
            report(shown ? CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
                         : CGRect(x: 0, y: 4, width: 0, height: tab))
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.report = { rect in if lights != rect { lights = rect } }
        return probe
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.report = { rect in if lights != rect { lights = rect } }
    }
}

/// The zyx mark that breathes while Desk reaches kilod.
let launchMark: CGFloat = 64

/// The height of a tab and of the "+" beside them: Safari's, in its unified toolbar.
let tab: CGFloat = 34

/// One inset for every edge: the conversation, the mod's panel and the composer line up on it.
let inset: CGFloat = 24
/// How far the floating bars sit from the window's edges: the tab row in Safari's 52pt toolbar leaves this above
/// and beside its 34pt tabs, and the composer leaves the same at the sides and bottom.
let edge: CGFloat = 9
/// The height of the tabs at the top and the composer at the bottom: the window's two floating bars match.
let bar: CGFloat = 40
/// The gap between a bar's edge and the buttons inside it, the same on every side.
let gap: CGFloat = 6
/// The height of a button inside a bar.
let knob = bar - 2 * gap
/// Where text starts inside a capsule field: clear of its round end, half the bar's height in.
let lead = bar / 2
/// The tallest a form of questions grows before it scrolls, as the phone's form does.
let tallest: CGFloat = 420

@available(macOS 26, *)
struct ChatView: View {
    let session: Session
    let tabs: Tabs
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.textSize) private var textSize
    /// The height the composer's words take, one line to eight.
    @State private var lineHeight: CGFloat = 18
    /// The tab row: a bar of the conversation's own, so the conversation blurs as it scrolls under it.
    let top: AnyView
    @State private var draft = ""
    /// The highlighted row of the slash command list.
    @State private var pick = 0
    /// How far back Up has gone in what was sent; nil while typing something new.
    @State private var back: Int?
    @State private var lastEscape = Date.distantPast
    /// The panel a command opened over the conversation.
    @State private var panel: DeskCommand.Panel?
    /// The open panel's rows for the keyboard: the composer keeps the focus and hands them its arrows.
    @State private var panelKeys = PanelKeys()
    @FocusState private var panelFocused: Bool
    /// What ⌘F looks for in the conversation, nil while the find bar is closed, and which found row is on screen.
    @State private var finding: String?
    @State private var found = 0
    @FocusState private var findFocused: Bool
    /// A file dragged over the window.
    @State private var dropping = false
    /// The attachment marks the words held last.
    @State private var marks: Set<String> = []
    /// Where the conversation is scrolled to, and a count of what was sent: each send goes to the bottom.
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var sends = 0

    /// The rows whose words hold what is looked for, oldest first.
    private var hits: [Int] {
        guard let finding, !finding.isEmpty else { return [] }
        return session.rows.filter { $0.text.localizedCaseInsensitiveContains(finding) }.map(\.id)
    }

    /// The commands that match what is typed after "/", while no space has been typed yet: names that start with it
    /// first, then names and descriptions that contain it.
    private var matches: [SlashCommand] {
        guard draft.hasPrefix("/"), !draft.contains(" "), !draft.contains("\n") else { return [] }
        let typed = draft.dropFirst().lowercased()
        let all = session.commands
        let found = all.filter { $0.name.lowercased().hasPrefix(typed) }
            + all.filter { !$0.name.lowercased().hasPrefix(typed) && $0.name.lowercased().contains(typed) }
            + (typed.count < 3 ? [] : all.filter { !$0.name.lowercased().contains(typed) && $0.description.lowercased().contains(typed) })
        return Array(found.prefix(8))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let rows = session.rows
                    let items = Item.group(rows)
                    let hit = hits.indices.contains(found) ? hits[found] : nil
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        // Bubbles in a run sit close; a new speaker starts a little further down.
                        let last = i == items.count - 1 || items[i + 1].kind != item.kind
                        Group {
                            switch item {
                            case .one(let row): RowView(row: row, tail: last, hit: hit == row.id).id(row.id)
                            case .steps(let steps): Steps(rows: steps, hit: hit)
                            }
                        }
                        .padding(.bottom, last ? 12 : 2)
                        .id(item.id)
                        .transition(item.kind == .you
                                    ? .scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity)
                                    : .offset(y: 10).combined(with: .opacity))
                    }
                    // Between the person's message and Claude's first words, something should move.
                    if session.working, session.ask == nil, !(rows.last?.live ?? false) {
                        Working()
                            .id(-1)
                            .transition(.opacity)
                    }
                }
                .animation(still ? .easeOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0.15), value: session.rows.count)
                .animation(.easeOut(duration: 0.2), value: session.working)
                .padding(inset)
            }
            // A tab whose rows are still on their way says so, instead of showing nothing.
            .overlay {
                if session.reading { ProgressView().controlSize(.small).transition(.opacity) }
            }
            .animation(.easeOut(duration: 0.15), value: session.reading)
            // While at the bottom, the view follows what is written; scrolled up, it stays put.
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollPosition($position)
            // What the person sends takes the view to the bottom, which then follows what Claude writes.
            .onChange(of: session.rows.count) {
                guard session.rows.last?.kind == .you else { return }
                withAnimation { position.scrollTo(edge: .bottom) }
            }
            .onChange(of: sends) { withAnimation { position.scrollTo(edge: .bottom) } }
            .onChange(of: hits.indices.contains(found) ? hits[found] : nil) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .safeAreaBar(edge: .top) {
            // What scrolls under the tabs blurs away, as under Safari's toolbar.
            top.background(alignment: .top) {
                Rectangle().fill(.ultraThinMaterial)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .padding(.bottom, -edge)
                    .ignoresSafeArea()
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                // The card, the mod's panel and the composer share one width.
                if let ask = session.ask {
                    if let form = ask.form {
                        FormCard(form: form, send: session.answer) { session.answer(allow: false) }
                    } else {
                        AskCard(ask: ask, answer: session.answer)
                    }
                }
                if finding != nil { findBar }
                if !matches.isEmpty { commandList }
                // The mod's panel is off unless asked for, while the window's own layout settles.
                if let panel = session.panel, ProcessInfo.processInfo.environment["ZYX_DESK_PANEL"] == "1" {
                    // The border line runs through the middle of its cell: half a cell out puts it on the edge.
                    Panel(node: panel)
                        .padding(.horizontal, -Panel.cell.width / 2)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .clipped()
                }
                // A command's panel takes the composer's place until Esc: worked from the keyboard, it takes no
                // words but a search's.
                if let panel { commandPanel(panel) } else { box }
            }
            .padding([.horizontal, .bottom], edge)
            // What scrolls under the composer blurs away, as under the tabs.
            .background(alignment: .bottom) {
                Rectangle().fill(.ultraThinMaterial)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)],
                                         startPoint: .top, endPoint: .bottom))
                    .padding(.top, -edge)
                    .ignoresSafeArea()
            }
        }
        .animation(.snappy(duration: 0.2), value: matches)
        .animation(.snappy(duration: 0.2), value: session.attached.map(\.id))
        .animation(.snappy(duration: 0.2), value: finding == nil)
        // Files dropped on the window go with the next message.
        .dropDestination(for: URL.self) { urls, _ in
            let found = urls.compactMap(Attachment.from)
            session.attached += found
            return !found.isEmpty
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: bar / 2 + edge).strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(edge / 2).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.15), value: dropping)
        .onChange(of: tabs.find) { finding = finding ?? ""; findFocused = true }
        .animation(.snappy(duration: 0.25), value: panel)
        .onChange(of: panel) { panelKeys.reset() }
        .onAppear {
            if let text = Self.carry { Self.carry = nil; draft = text }
            // The words start empty in a tab opened again: what is still attached gets its marks back.
            for item in session.attached where !item.tag.isEmpty && !draft.contains(item.tag) { draft += item.tag + " " }
            tag()

        }
        .task {
            // The launch's message goes in as if typed, once Claude Code runs.
            // `ZYX_DESK_DRAFT` is typed and left unsent, to check the command list.
            let env = ProcessInfo.processInfo.environment
            guard !Self.launched else { return }
            Self.launched = true
            while !session.running { try? await Task.sleep(for: .milliseconds(100)) }
            // `ZYX_DESK_ATTACH` lists files, split by commas, to send with that message.
            session.attached += (env["ZYX_DESK_ATTACH"] ?? "").split(separator: ",")
                .compactMap { Attachment.from(URL(fileURLWithPath: String($0))) }
            if let line = env["ZYX_DESK_PROMPT"], !line.isEmpty { draft = line; send() }
            if let text = env["ZYX_DESK_DRAFT"] { draft = text }
            // `ZYX_DESK_FIND` opens the find bar looking for it, once the conversation has loaded.
            if let text = env["ZYX_DESK_FIND"] {
                try? await Task.sleep(for: .seconds(4))
                finding = text
                found = max(0, hits.count - 1)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            session.resize(columns: Int((width - 2 * inset) / Panel.cell.width))
        }
    }

    private var composer: some View {
        BadgeField(text: $draft, height: $lineHeight, attached: session.attached,
                   font: Mono.nsFont(textSize), editable: !session.ended,
                   keys: FieldKeys(send: sendKey, tab: tabKey, up: upKey, down: downKey, escape: escapeKey))
            .frame(height: lineHeight)
            .overlay(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(session.ended ? "Session ended" : session.suggestion)
                        .foregroundStyle(.tertiary).lineLimit(1).allowsHitTesting(false)
                }
            }
            .onChange(of: draft) { old, new in
                pick = min(pick, max(0, matches.count - 1))
                untag(old, new)
            }
            .onChange(of: session.attached.map(\.id)) { tag() }
            .onChange(of: session.tasksAsked) { panel = .tasks }
    }

    /// Return sends, or picks the highlighted command; Shift+Return is left to the field, a new line.
    private func sendKey() -> Bool {
        if !matches.isEmpty, matches.indices.contains(pick), draft != "/" + matches[pick].name {
            choose(matches[pick])
            return true
        }
        send()
        return true
    }

    /// Tab picks the highlighted command, or takes the suggestion, as in Claude Code.
    private func tabKey() -> Bool {
        if matches.indices.contains(pick) { choose(matches[pick]); return true }
        guard draft.isEmpty, !session.suggestion.isEmpty else { return false }
        draft = session.suggestion
        return true
    }

    /// Up and Down move through the command list, or with nothing typed, through what was sent before.
    private func upKey() -> Bool {
        if !matches.isEmpty { pick = (pick - 1 + matches.count) % matches.count; return true }
        let sent = session.sent
        guard !sent.isEmpty, draft.isEmpty || back != nil, !draft.contains("\n") || back != nil else { return false }
        let next = max(0, (back ?? sent.count) - 1)
        back = next
        draft = sent[next]
        return true
    }

    private func downKey() -> Bool {
        if !matches.isEmpty { pick = (pick + 1) % matches.count; return true }
        guard let at = back else { return false }
        let sent = session.sent
        if at + 1 < sent.count { back = at + 1; draft = sent[at + 1] } else { back = nil; draft = "" }
        return true
    }

    /// Escape clears the list or the field; Escape twice takes back the last message, as in Claude Code: the
    /// conversation goes back to before it, and it comes back to the field.
    private func escapeKey() -> Bool {
        if finding != nil { closeFind(); return true }
        let twice = Date.now.timeIntervalSince(lastEscape) < 0.5
        lastEscape = .now
        if twice, let row = session.rows.last(where: { $0.kind == .you }) {
            lastEscape = .distantPast
            Task { await withdraw(row) }
            return true
        }
        // While Claude works and nothing is typed, Escape stops it, as in the terminal.
        if draft.isEmpty && session.working { session.interrupt(); return true }
        if !draft.isEmpty {
            draft = ""
            back = nil
        }
        return true
    }

    /// Takes back the message: this tab goes on from before it, with its words and pictures in the field.
    private func withdraw(_ row: Session.Row) async {
        guard let next = await session.withdraw(row) else { return }
        // The pictures get the marks the words already hold, in order; one without a mark gets a new one.
        let marks = row.text.matches(of: /\[image (\d+)\]/).map { (String($0.0), Int($0.1) ?? 0) }
        for (i, picture) in row.pictures.enumerated() {
            // The picture as it was sent, not the small copy the conversation shows.
            let whole = row.originals.indices.contains(i) ? NSImage(data: row.originals[i]) ?? picture : picture
            guard var item = Attachment.picture(whole, name: "Image") else { continue }
            if i < marks.count { item.tag = marks[i].0 }
            next.attached.append(item)
        }
        next.tagged = max(session.tagged, marks.map(\.1).max() ?? 0)
        Self.carry = row.text
        tabs.replace(session, with: next)
    }

    /// Two pieces of glass: the field and send, with what is attached in a row above them. Pictures and files come in
    /// by ⌘V or by dropping them on the window.
    private func commandPanel(_ panel: DeskCommand.Panel) -> some View {
        CommandPanel(panel: panel, session: session, actions: panelActions)
            .environment(panelKeys)
            .environment(\.panelSearches, panel.searches)
            .environment(\.panelQuery, panelKeys.query)
            .fixedSize(horizontal: false, vertical: true)
            .glassEffect(.regular, in: .rect(cornerRadius: bar / 2))
            .focusable()
            .focusEffectDisabled()
            .focused($panelFocused)
            .onKeyPress(phases: [.down, .repeat]) { panelKey($0, searches: panel.searches) }
            .onAppear { DispatchQueue.main.async { panelFocused = true } }
            .transition(.opacity.combined(with: .offset(y: 8)))
    }

    /// The panel's keys: ↑ ↓ pick a row or scroll, Return ← → do what the row says, Tab turns the page, Esc
    /// closes, and in a panel that searches, what is typed searches.
    private func panelKey(_ press: KeyPress, searches: Bool) -> KeyPress.Result {
        let done: Bool
        switch press.key {
        case .upArrow: done = panelKeys.step(-1)
        case .downArrow: done = panelKeys.step(1)
        case .leftArrow: done = panelKeys.left()
        case .rightArrow: done = panelKeys.right()
        case .return: done = panelKeys.enter()
        case .tab: done = panelKeys.turn()
        case .escape: panel = nil; done = true
        case .delete where searches && !panelKeys.query.isEmpty: panelKeys.query.removeLast(); done = true
        default:
            let plain = press.modifiers.subtracting(.shift).isEmpty
            let typed = press.characters.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
            guard searches, plain, typed, !press.characters.isEmpty else { return .ignored }
            panelKeys.query += press.characters
            done = true
        }
        return done ? .handled : .ignored
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !session.attached.isEmpty { attachments }
            GlassEffectContainer(spacing: 8) { HStack(alignment: .bottom, spacing: 8) {
                composer.padding(.vertical, 8).frame(minHeight: tab)
                .padding(.horizontal, lead - gap)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: .rect(cornerRadius: tab / 2))
                sendButton
            } }
        }
    }

    /// Gives each new attachment a mark at the end of the words, and takes the marks of removed ones out.
    private func tag() {
        for i in session.attached.indices where session.attached[i].tag.isEmpty {
            session.tagged += 1
            let tag = "[\(session.attached[i].isPicture ? "image" : "file") \(session.tagged)]"
            session.attached[i].tag = tag
            draft += (draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") ? "" : " ") + tag + " "
        }
        for tag in marks where !session.attached.contains(where: { $0.tag == tag }) {
            draft = draft.replacingOccurrences(of: tag + " ", with: "").replacingOccurrences(of: tag, with: "")
        }
        marks = Set(session.attached.map(\.tag))
    }

    /// A mark gone from the words takes its attachment off. A Backspace inside a mark takes the whole mark.
    private func untag(_ old: String, _ new: String) {
        let gone = session.attached.filter { !$0.tag.isEmpty && !new.contains($0.tag) }
        guard !gone.isEmpty else { return }
        for item in gone {
            guard old.count - new.count == 1, let range = old.range(of: item.tag) else { continue }
            var i = range.lowerBound
            while i < range.upperBound {
                var shorter = old
                shorter.remove(at: i)
                if shorter == new {
                    let whole = range.upperBound < old.endIndex && old[range.upperBound] == " "
                        ? range.lowerBound..<old.index(after: range.upperBound) : range
                    var trimmed = old
                    trimmed.removeSubrange(whole)
                    draft = trimmed
                    break
                }
                i = old.index(after: i)
            }
        }
        let tags = Set(gone.map(\.tag))
        marks.subtract(tags)
        session.attached.removeAll { tags.contains($0.tag) }
    }

    /// The send button, tinted once there is something to send.
    private var sendButton: some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && session.attached.isEmpty || session.ended
        return Button(action: send) {
            Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                .frame(width: tab, height: tab).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(empty ? .regular.interactive() : .regular.tint(.accentColor).interactive(), in: .circle)
        .foregroundStyle(empty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
        .disabled(empty)
        .animation(.snappy, value: empty)
        .help("Send (Return)")
    }

    /// Whether the launch's typing has been done, in the first tab only.
    @MainActor static var launched = false

    private var panelActions: PanelActions {
        PanelActions(fill: { name in panel = nil; draft = "/\(name) " },
                     write: { text in panel = nil; draft = text },
                     open: { tabs.open($0) },
                     replace: { next, text in panel = nil; tabs.replace(session, with: next); Self.carry = text },
                     close: { panel = nil })
    }

    /// The folder a /cd found untrusted, waiting for the same /cd again.
    @MainActor static var untrusted: (path: String, directory: String)?

    /// Text for the composer of the session that takes this one's place (/rewind).
    @MainActor static var carry: String?

    private func send() {
        let line = draft
        sends += 1
        draft = ""
        back = nil
        if !session.attached.isEmpty {
            let attachments = session.attached
            session.attached = []
            Task { await session.send(line, with: attachments) }
            return
        }
        guard let (name, argument) = DeskCommand.split(line), let action = DeskCommand.action(name) else {
            session.send(line)
            return
        }
        // A panel command with an argument, such as `/model sonnet`, goes to Claude Code when it takes it.
        if case .panel = action, !argument.isEmpty,
           session.commands.contains(where: { $0.name == name && DeskCommand.table[name]?.about != $0.description }) {
            session.send(line)
            return
        }
        run(name, argument, action)
    }

    /// Does what a command asks, where Claude Code's headless mode would not.
    private func run(_ name: String, _ argument: String, _ action: DeskCommand.Action) {
        // The host keeps a followed session's Claude Code: what would start another one from here does not apply.
        if session.follows {
            switch action {
            case .local(.restart), .local(.fork), .local(.addDir), .local(.btw), .terminal:
                session.note("/\(name) is not available for a session \(session.host) keeps.")
                return
            default: break
            }
        }
        switch action {
        case .panel(let page):
            panel = page
        case .control(let subtype):
            Task {
                let reply = await session.control(subtype)
                session.note(reply.error.map { "/\(name) failed: \($0)" } ?? "/\(name): done.")
            }
        case .terminal:
            let opened = TerminalWindow.open(host: session.host, folder: session.folder,
                                             command: "/" + name + (argument.isEmpty ? "" : " " + argument))
            session.note(opened ? "/\(name) runs in a terminal on \(session.host): Claude Code shows it only there."
                                : "/\(name) needs a terminal, and Ghostty did not open.")
        case .unavailable(let reason):
            session.note("/\(name): \(reason)")
        case .local(let local):
            switch local {
            case .copy:
                let replies = session.rows.filter { $0.kind == .claude }
                let n = max(1, Int(argument) ?? 1)
                guard replies.count >= n else { session.note("No reply to copy."); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(replies[replies.count - n].text, forType: .string)
                session.note("Copied.")
            case .export:
                Task { await export() }
            case .exit:
                tabs.close(session)
            case .restart:
                let next = session.again()
                tabs.replace(session, with: next)
                next.note("Claude Code restarted; the conversation goes on.")
            case .fork:
                guard !session.sessionID.isEmpty else { session.note("Nothing to copy yet."); return }
                let copy = session.again(fork: true)
                tabs.open(copy)
                copy.note("A copy of the conversation: what is said here stays here.")
            case .btw:
                guard !argument.isEmpty else { draft = "/btw "; return }
                Task { await sideQuestion(argument) }
            case .cd:
                guard !argument.isEmpty else { draft = "/cd "; return }
                Task {
                    // The same /cd twice trusts a folder Claude has not worked in, as the terminal's prompt does.
                    let trusted = Self.untrusted.flatMap { $0.path == argument ? $0.directory : nil }
                    Self.untrusted = nil
                    let result = await session.move(to: argument, trusted: trusted)
                    if let error = result.error { session.note("Could not move: \(error)") }
                    else if let directory = result.untrusted {
                        Self.untrusted = (argument, directory)
                        session.note("Claude has not worked in \(directory) before. Send /cd \(argument) again to trust it and move.")
                    } else { session.note("Now in \(session.folder.trimmingCharacters(in: CharacterSet(charactersIn: "'"))).") }
                }
            case .addDir:
                guard !argument.isEmpty else { draft = "/add-dir "; return }
                guard !session.sessionID.isEmpty else { session.note("Send a message first, then add the folder."); return }
                let next = session.again(dirs: session.dirs + [argument])
                tabs.replace(session, with: next)
                next.note("Claude may also work in \(argument) now.")
            }
        }
    }

    /// Saves the conversation as the terminal's /export writes it.
    private func export() async {
        let reply = await session.control("export_conversation")
        guard let text = reply.body["text"]?.string else { session.note("Could not export: \(reply.error ?? "no text")"); return }
        let save = NSSavePanel()
        save.nameFieldStringValue = reply.body["default_filename"]?.string ?? "conversation.txt"
        guard save.runModal() == .OK, let url = save.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8); session.note("Saved to \(url.path).") }
        catch { session.note("Could not save: \(error.localizedDescription)") }
    }

    /// A question beside the conversation: a copy of it answers once, and this one goes on undisturbed.
    private func sideQuestion(_ question: String) async {
        guard !session.sessionID.isEmpty else { session.note("Send a message first."); return }
        let asked = "**btw** " + question
        let id = session.note(asked + "\n\n…")
        let (ok, output) = await Host.run(session.host, "cd \(session.folder) && claude -p --resume \(Host.quote(session.sessionID)) --fork-session --no-session-persistence --permission-mode plan \(Host.quote(question))")
        session.renote(id, asked + "\n\n" + (ok ? output.trimmingCharacters(in: .whitespacesAndNewlines) : "The side question failed."))
    }

    private func choose(_ command: SlashCommand) {
        pick = 0
        // A panel needs nothing after its name: open it at once.
        if case .panel(let page)? = DeskCommand.action(command.name) {
            draft = ""
            panel = page
            return
        }
        draft = "/\(command.name) "
    }

    /// What waits to go with the next message: thumbnails in a row from the left, each with a way to take it off.
    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(session.attached) { item in
                    Group {
                        if let preview = item.preview {
                            // The picture keeps its own shape: only the height is fixed.
                            Image(nsImage: preview).resizable().scaledToFit()
                                .frame(maxWidth: chip * 3, maxHeight: chip)
                        } else {
                            Image(systemName: "doc").font(.title2).foregroundStyle(.secondary)
                                .frame(width: chip * 0.75, height: chip)
                        }
                    }
                    .frame(height: chip)
                    .background(.quaternary)
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) {
                        Button { session.attached.removeAll { $0.id == item.id } } label: {
                            Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                        .help("Remove")
                    }
                    .help(item.name)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
        }
        .scrollIndicators(.never)
    }

    /// The side of a thumbnail in the composer.
    private let chip: CGFloat = 96

    /// ⌘F: what to look for, how many rows hold it, and a step through them. Return goes to the next, Escape closes.
    private var findBar: some View {
        let count = hits.count
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in conversation", text: Binding(get: { finding ?? "" }, set: { finding = $0; found = max(0, hits.count - 1) }))
                .textFieldStyle(.plain)
                .focused($findFocused)
                .onSubmit { step(-1) }
                .onKeyPress(.escape) { closeFind(); return .handled }
            Text(finding?.isEmpty ?? true ? "" : count == 0 ? "None" : "\(found + 1) of \(count)")
                .foregroundStyle(.secondary).monospacedDigit()
            Button { step(-1) } label: { Image(systemName: "chevron.up").frame(width: knob, height: knob).contentShape(.circle) }
                .buttonStyle(.plain).disabled(count == 0).help("Earlier")
            Button { step(1) } label: { Image(systemName: "chevron.down").frame(width: knob, height: knob).contentShape(.circle) }
                .buttonStyle(.plain).disabled(count == 0).help("Later")
            Button(action: closeFind) { Image(systemName: "xmark").frame(width: knob, height: knob).contentShape(.circle) }
                .buttonStyle(.plain).help("Close (Esc)")
        }
        .padding(.leading, lead).padding(.trailing, gap)
        .frame(maxWidth: .infinity, minHeight: bar, maxHeight: bar)
        .glassEffect(.regular, in: .rect(cornerRadius: bar / 2))
        .transition(.opacity.combined(with: .offset(y: 8)))
    }

    /// Moves to the found row before (-1) or after (1) the one on screen, round the ends. The newest comes first.
    private func step(_ by: Int) {
        let count = hits.count
        guard count > 0 else { return }
        found = (found + by + count) % count
    }

    private func closeFind() {
        finding = nil
        found = 0
    }

    /// The commands that match what is typed, above the composer.
    private var commandList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.name) { i, command in
                HStack(spacing: 12) {
                    Text("/" + command.name).lineLimit(1).layoutPriority(1)
                    Text(command.description).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, inset - edge)
                .frame(height: knob)
                .background(i == pick ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear), in: .capsule)
                .contentShape(.capsule)
                .onTapGesture { choose(command) }
                .onHover { if $0 { pick = i } }
            }
        }
        .padding(gap)
        .glassEffect(.regular, in: .rect(cornerRadius: bar / 2))
        .transition(.opacity.combined(with: .offset(y: 8)))
    }

}

/// What the conversation shows: a message on its own, or the steps between two messages (thinking and tools)
/// together, so a long run of them folds into one line.
enum Item {
    case one(Session.Row)
    case steps([Session.Row])

    /// Apart from a row's own id; -1 is the working dots.
    var id: Int {
        switch self {
        case .one(let row): row.id
        case .steps(let rows): -2 - rows[0].id
        }
    }

    var kind: Session.Row.Kind {
        switch self {
        case .one(let row): row.kind
        case .steps: .tool
        }
    }

    static func group(_ rows: [Session.Row]) -> [Item] {
        var items: [Item] = []
        for row in rows {
            guard row.kind == .tool || row.kind == .thinking else { items.append(.one(row)); continue }
            if case .steps(let steps)? = items.last { items[items.count - 1] = .steps(steps + [row]) }
            else { items.append(.steps([row])) }
        }
        return items
    }
}

/// Steps in a row fold into one line that counts them by name: "Bash 6, Thought 3". While one still runs, it shows
/// under the line; a click opens them all.
@available(macOS 26, *)
struct Steps: View {
    let rows: [Session.Row]
    /// The row ⌘F found, which opens the steps that hold it.
    let hit: Int?
    @Environment(\.textSize) private var textSize
    @State private var open = false

    private var busy: Bool { rows.contains { $0.live || ($0.kind == .tool && $0.state == .running) } }
    private var failed: Bool { rows.contains { $0.kind == .tool && $0.state == .failed } }

    private var counts: String {
        var order: [String] = []
        var count: [String: Int] = [:]
        for row in rows {
            let name = row.kind == .thinking ? "Thought" : row.tool
            if count[name] == nil { order.append(name) }
            count[name, default: 0] += 1
        }
        return order.map { count[$0]! > 1 ? "\($0) \(count[$0]!)" : $0 }.joined(separator: ", ")
    }

    var body: some View {
        if rows.count == 1 {
            RowView(row: rows[0], tail: true, hit: hit == rows[0].id).id(rows[0].id)
        } else {
            let shown = open || rows.contains { $0.id == hit }
            VStack(alignment: .leading, spacing: 2) {
                Button { withAnimation(.snappy) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: busy ? "ellipsis" : failed ? "xmark" : "checkmark")
                            .contentTransition(.symbolEffect(.replace))
                            .symbolEffect(.variableColor.iterative, isActive: busy)
                            .foregroundStyle(failed ? .red : .secondary)
                            .frame(width: textSize * 1.6, alignment: .leading)
                        Text(counts).foregroundStyle(.secondary).lineLimit(1).shimmer(busy)
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(shown ? 90 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .animation(.snappy, value: busy)
                if shown {
                    ForEach(rows) { row in
                        RowView(row: row, tail: false, hit: hit == row.id).id(row.id)
                    }
                    .padding(.leading, textSize * 1.6)
                    .transition(.opacity.combined(with: .offset(y: -4)))
                } else if busy, let last = rows.last {
                    RowView(row: last, tail: true, hit: false).id(last.id)
                        .transition(.opacity)
                }
            }
        }
    }
}

/// The conversation in plain rounded bubbles: the person's on the right, Claude's on the left, the same quiet gray.
@available(macOS 26, *)
struct RowView: View {
    let row: Session.Row
    let tail: Bool
    /// The row ⌘F found: outlined in the accent color.
    var hit = false
    @Environment(\.textSize) private var textSize
    @State private var open = false
    private let bubble = Color(nsColor: .systemGray).opacity(0.22)

    /// The person's words, each mark for a picture drawn as the badge the composer showed for it.
    private var marked: Text {
        guard PictureMarks.has(row.text) else { return Text(row.text) }
        let font = Mono.nsFont(textSize)
        return PictureMarks.pieces(row.text).reduce(Text("")) { shown, piece in
            switch piece {
            case .words(let words): Text("\(shown)\(words)")
            case .mark(let label):
                Text("\(shown)\(Text(Image(nsImage: Badge.picture(label, font: font))).baselineOffset(font.descender))")
            }
        }
    }

    var body: some View {
        switch row.kind {
        case .you:
            VStack(alignment: .trailing, spacing: 4) {
                if !row.pictures.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(row.pictures.enumerated()), id: \.offset) { _, picture in
                            Image(nsImage: picture).resizable().scaledToFit()
                                .frame(maxWidth: 240, maxHeight: 180).clipShape(.rect(cornerRadius: 12))
                        }
                    }
                }
                ForEach(row.files, id: \.self) { name in
                    Label(name, systemImage: "doc").foregroundStyle(.secondary)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(bubble, in: .rect(cornerRadius: 18))
                }
                if !row.text.isEmpty {
                    marked
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(bubble, in: .rect(cornerRadius: 18))
                        .overlay { if hit { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.accentColor, lineWidth: 2) } }
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 96)
        case .claude:
            Streamed(text: row.text, live: row.live)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(bubble, in: .rect(cornerRadius: 18))
                .overlay { if hit { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.accentColor, lineWidth: 2) } }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 96)
        case .note:
            // Desk's own line: quiet, on the conversation's edge, no bubble.
            Text(LocalizedStringKey(row.text))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
                .padding(.horizontal, 14)
                .padding(.trailing, 96)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .thinking:
            fold(icon: Mark(busy: row.live), title: row.live ? "Thinking" : thought, detail: "", busy: row.live) {
                Text(row.text).foregroundStyle(.secondary).textSelection(.enabled)
            }
        case .tool:
            fold(icon: Image(systemName: row.state == .failed ? "xmark" : row.state == .done ? "checkmark" : "ellipsis")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.variableColor.iterative, isActive: row.state == .running),
                 title: row.tool, detail: row.text, busy: row.state == .running) {
                ScrollView {
                    Text(row.output.isEmpty ? "No output" : row.output)
                        .foregroundStyle(row.state == .failed ? .red : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 240)
                .background(.fill.quaternary, in: .rect(cornerRadius: 8))
            }
        }
    }

    /// A line that opens to show more, its icon on the same edge as the text above and below it.
    private var thought: String {
        guard let took = row.took, took >= 1 else { return "Thought" }
        return "Thought for \(Int(took.rounded()))s"
    }

    private func fold<Icon: View, Content: View>(icon: Icon, title: String, detail: String, busy: Bool,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    // A running tool's dots pulse, then turn into a check or a cross.
                    icon.foregroundStyle(row.state == .failed ? .red : .secondary)
                        .frame(width: textSize * 1.6, alignment: .leading)
                    Text(title).foregroundStyle(.secondary).shimmer(busy)
                        .contentTransition(.opacity)
                    Text(detail).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .animation(.snappy, value: row.state)
            .animation(.smooth, value: title)
            if open { content().transition(.opacity.combined(with: .offset(y: -4))) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }
}

/// Claude Code asks before a tool runs: Allow is the one primary action.
@available(macOS 26, *)
struct AskCard: View {
    let ask: Session.Ask
    let answer: (Bool) -> Void

    private func choice(_ title: String, weight: Font.Weight, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(weight).padding(.horizontal, 12).frame(height: knob).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    var body: some View {
        // One line, as tall as the composer under it.
        HStack(spacing: 8) {
            Text(ask.tool).fontWeight(.semibold)
            Text(ask.summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            choice("Deny", weight: .regular) { answer(false) }
            choice("Allow", weight: .bold) { answer(true) }.keyboardShortcut(.defaultAction)
        }
        .padding(.leading, inset - edge)
        .padding(.trailing, gap)
        .frame(maxWidth: .infinity, minHeight: bar, maxHeight: bar)
        .glassEffect(.regular, in: .rect(cornerRadius: bar / 2))
    }
}

/// Claude is at work and nothing shows yet: zyx's mark turning and a gloss over the word.
@available(macOS 26, *)
struct Working: View {
    @Environment(\.textSize) private var textSize

    var body: some View {
        HStack(spacing: 8) {
            Mark(busy: true)
                .frame(width: textSize * 1.6, alignment: .leading)
            Text("Working").foregroundStyle(.secondary).shimmer(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }
}

/// The whole window is see-through glass: the desktop shows through it, blurred.
struct WindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

