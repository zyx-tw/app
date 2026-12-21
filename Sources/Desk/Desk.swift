import AppKit
import Chat
import SwiftUI
import ZyxKit
import ZyxUI

/// The open sessions, one per tab, and the one on screen.
@available(macOS 26, *)
@MainActor @Observable
final class Tabs {
    private(set) var sessions: [Session]
    private(set) var selected = 0 {
        // kilod hears at once whether home is the tab on screen: what comes into another tab is not seen.
        didSet { if selected != oldValue { Presence.shared.report(force: false) } }
    }
    /// Whether the tabs' sidebar shows; the window remembers it. With the tabs on top it starts closed.
    var sidebar = UserDefaults.standard.object(forKey: "desk.sidebar") as? Bool
        ?? !UserDefaults.standard.bool(forKey: "desk.tabsOnTop") {
        didSet { UserDefaults.standard.set(sidebar, forKey: "desk.sidebar") }
    }
    /// The setting View > Tabs on Top (issue #430, off by default): the tabs in one row under the window's top bar
    /// (`TabsRow`), the sidebar closed until ⌃⌘S or its button opens it.
    var onTop = UserDefaults.standard.bool(forKey: "desk.tabsOnTop") {
        didSet {
            UserDefaults.standard.set(onTop, forKey: "desk.tabsOnTop")
            // One list of tabs on screen: the row, or the column.
            sidebar = !onTop
        }
    }
    /// How tall the conversation's bottom bar (the composer, with a card or a panel over it) stands: the tabs' column
    /// ends above it, so the whole bar stays in front and takes every click.
    var bar: CGFloat = 0
    var current: Session? { sessions.indices.contains(selected) ? sessions[selected] : nil }

    /// Asks the conversation on screen to open its find bar (⌘F).
    var find = 0

    /// The task list kilod gives (`{"board": true}`): the button counts what waits on the person, and a tab whose task
    /// waits shows waiting.
    private(set) var board = RemoteBoard()
    private var readingBoard = false
    /// The Life page under the tabs (issue #401): the last 7 days kilod gives (`{"life": true}`, made by `kilo-life`).
    private(set) var life: LifeSummary?

    /// Where the open tabs are kept for the next launch; `ZYX_DESK_STATE` names another key, for checks.
    private let key = ProcessInfo.processInfo.environment["ZYX_DESK_STATE"] ?? "desk.tabs"
    /// A launch for a check (`ZYX_DESK_PROMPT`, `ZYX_DESK_DRAFT`) neither shows the tab last on screen nor remembers
    /// the one it shows.
    private let remembers: Bool

    init() {
        let env = ProcessInfo.processInfo.environment
        // For checks without typing: `ZYX_DESK_PROMPT` is typed into the tab on screen (ChatView.launch).
        remembers = ["ZYX_DESK_PROMPT", "ZYX_DESK_DRAFT", "ZYX_DESK_SAMPLE"].allSatisfy { env[$0] == nil }
        // kilod keeps the tabs: they come from it (`start`), not from here.
        sessions = []
        // A check opens on the tab its own `ZYX_DESK_STATE` names, never on home by default.
        shown = UserDefaults.standard.string(forKey: key + ".followed")
        Session.watch = { [weak self] session, event in self?.heard(event, from: session) }
        Presence.shared.homeShown = { [weak self] in self?.current?.home == true }
        Notifier.shared.show = { [weak self] id in
            DeskWindow.shared.show()
            guard let self, let i = sessions.firstIndex(where: { $0.id.uuidString == id }) else { return }
            select(i)
        }
    }

    /// Remembers which tab is on screen: the tabs themselves are kilod's to keep.
    func save() {
        guard remembers else { return }
        UserDefaults.standard.set(current?.sessionID, forKey: key + ".followed")
    }

    /// A tab finished or asks: a notice, unless the person is looking at that tab.
    private func heard(_ event: Session.Event, from session: Session) {
        if event == .moved { save(); return }
        guard !(NSApp.isActive && current === session) else { return }
        switch event {
        case .done:
            let reply = session.rows.last(where: { $0.kind == .claude }).map(session.words) ?? ""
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
        // A screenshot's made-up tabs, on the work tab: nothing is followed.
        if let sample = ProcessInfo.processInfo.environment["ZYX_DESK_SAMPLE"] {
            if sample == "perf" { return perf() }
            sessions = Session.samples()
            // `ZYX_DESK_SAMPLE=home` opens on home instead.
            selected = sample == "home" || sample == "paragraphs" ? 0 : sessions.count - 1
            board = Session.sampleBoard(sessions)
            life = LifeSummary.sample()
            return
        }
        let watch = TabWatch(host: DeskHost.followed) { [weak self] tabs, running in self?.heard(tabs, running: running) }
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

    /// A performance check: home's long conversation on screen, and the same tabs heard from a made-up kilod twice a
    /// second, as the real one sends them while other tabs work. Nothing should move but the state icons.
    private func perf() {
        sessions = Session.perfSamples()
        homeID = sessions[0].sessionID
        selected = 0
        Perf.start()
        // `ZYX_DESK_STREAM` pieces a second stream into home's conversation, as a reply is written.
        if let rate = ProcessInfo.processInfo.environment["ZYX_DESK_STREAM"].flatMap(Double.init), rate > 0 {
            Task { [weak self] in
                while let self {
                    try? await Task.sleep(for: .seconds(1 / rate))
                    // A paragraph of about 200 letters, as Claude writes them.
                    Perf.streamed += 1
                    sessions[0].perfGrow(Perf.streamed % 40 == 0 ? "寫一點字。\n\n" : "寫一點字 ")
                }
            }
        }
        Task { [weak self] in
            while let self {
                let listed = sessions.map {
                    RemoteSession(id: $0.sessionID, name: $0.title, status: $0.working ? "working" : "idle",
                                  working: $0.working, waiting: $0.secret != nil, since: 0)
                }
                heard(listed, running: Set(listed.map(\.id)))
                try? await Task.sleep(for: .milliseconds(500))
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
        guard DeskHost.homeTab != nil, !findingHome else { return }
        findingHome = true
        Task {
            let id = await Kilod.home(DeskHost.followed)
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
        // Set only when it changes: each write tells every view that reads it, on every list kilod sends.
        for session in next where session.home != (session.sessionID == homeID) { session.home = session.sessionID == homeID }
        if let i = next.firstIndex(where: \.home), i > 0 { next.insert(next.remove(at: i), at: 0) }
        if listed.first?.id == homeID { movingHome = false; return }
        guard !movingHome else { return }
        movingHome = true
        Task { if await !Kilod.move(homeID, to: 0, on: DeskHost.followed) { movingHome = false } }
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
                if kept.engine != one.engine { kept.engine = one.engine }
                if kept.permissionMode != one.permissionMode { kept.permissionMode = one.permissionMode }
                next.append(kept)
            } else {
                let made = Session(one.id, named: one.name, asleep: !running.contains(one.id))
                made.engine = one.engine
                made.permissionMode = one.permissionMode
                next.append(made)
            }
        }
        next += sessions.filter { made.contains($0.sessionID) }
        pinHome(listed, into: &next)
        for gone in sessions where !next.contains(where: { $0 === gone }) { gone.stop() }
        // A tab that changed may have taken, waited on or finished a task.
        if watch != nil { Task { await readBoard() } }
        var place = min(selected, max(0, next.count - 1))
        if let want = shown, let i = next.firstIndex(where: { $0.sessionID == want }) {
            place = i
            shown = nil
        } else if let on, let i = next.firstIndex(where: { $0 === on }) {
            place = i
        }
        // kilod sends the list on every change in any tab, most often with the same tabs in the same order. Writing
        // them anyway tells the whole window to update: the split view lays out the conversation again, every time.
        if !next.elementsEqual(sessions, by: ===) || place != selected {
            withAnimation(.snappy) {
                if !next.elementsEqual(sessions, by: ===) { sessions = next }
                if place != selected { selected = place }
            }
        }
        // A tab with something under way is followed at once, for its notices; the others when they are shown.
        for one in listed where one.working || one.waiting || one.background {
            sessions.first { $0.sessionID == one.id }?.wake()
        }
        // A tab that waits on the person with no question on the stream holds a form for secrets; one that no longer
        // waits was answered, here or on the phone, and its form goes.
        for one in listed {
            guard let session = sessions.first(where: { $0.sessionID == one.id }) else { continue }
            if one.waiting { if session.secret == nil { session.lookForSecret() } } else if session.secret != nil { session.secret = nil }
        }
        // There is always a tab to type in.
        if sessions.isEmpty { open() } else { current?.wake() }
        save()
    }

    /// Shows a tab kilod made or opened, unless it is already here.
    private func add(_ id: String, named name: String? = nil) {
        if let i = sessions.firstIndex(where: { $0.sessionID == id }) { return select(i) }
        made.insert(id)
        let session = Session(id, named: name)
        withAnimation(.snappy) {
            sessions.append(session)
            selected = sessions.count - 1
        }
        session.start()
        save()
    }

    /// Opens a tab on the conversation `id`, or on a new one: kilod makes the tab, for every client, and Desk shows
    /// it once it has an id.
    func open(_ id: String? = nil) {
        let host = DeskHost.followed
        if let id {
            if let i = sessions.firstIndex(where: { $0.sessionID == id }) { return select(i) }
            Task { if await Kilod.open(id, on: host) { add(id) } }
            return
        }
        guard !creating else { return }
        creating = true
        Task {
            if let id = await Kilod.create(host) { add(id) }
            creating = false
        }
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
        // A tab closes on the host, for every client; the last one gives way to a new one.
        guard !session.sessionID.isEmpty else { return }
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
        if !session.sessionID.isEmpty {
            let target = sessions[..<place].filter { !$0.sessionID.isEmpty }.count
            Task {
                // kilod did not take it: its next list puts the tabs back.
                if await !Kilod.move(session.sessionID, to: target, on: session.host) { watch?.refresh() }
            }
        }
        save()
    }

    /// Reads the task list again; a list that did not change is not written.
    func readBoard() async {
        guard watch != nil, !readingBoard else { return }
        readingBoard = true
        defer { readingBoard = false }
        guard let answer = await Kilod.ask(DeskHost.followed, ["board": true]),
              let data = try? JSONSerialization.data(withJSONObject: answer),
              let read = try? JSONDecoder().decode(RemoteBoard.self, from: data), read != board else { return }
        withAnimation(.snappy) { board = read }
    }

    /// Reads the Life page's 7 days again; nothing changes when kilod did not answer.
    func readLife() async {
        guard watch != nil, let answer = await Kilod.ask(DeskHost.followed, ["life": true]),
              let data = try? JSONSerialization.data(withJSONObject: answer),
              let read = try? JSONDecoder().decode(LifeSummary.self, from: data), read != life else { return }
        withAnimation(.snappy) { life = read }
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
    func watchKeys(in desk: NSWindow) {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak desk] event in
            // zyx's other windows, the island's, keep their keys. Known by the window itself, not its title: SwiftUI
            // writes the title from `navigationTitle`, and an empty one there (#196) let every ⌘V past (12-10).
            guard MainActor.assumeIsolated({ Self.isDesk(event.window, desk) }) else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // ⌘V with a screenshot or files copied in Finder attaches them to the message; text pastes as text.
            // The key's code, not its letter: with Zhuyin or another input method the letter is the method's own.
            if mods == .command, event.keyCode == 9 {
                let taken = MainActor.assumeIsolated { () -> Bool in
                    guard let session = self?.current else { return false }
                    return Self.paste(into: session)
                }
                if taken { return nil }
            }
            // Under such an input method the menu misses ⌘A, ⌘C, ⌘V, ⌘X and ⌘Z: send them as the menu would.
            if mods == .command || mods == [.command, .shift] && event.keyCode == 6,
               let letter = Self.editKeys[event.keyCode], event.charactersIgnoringModifiers?.lowercased() != letter.key {
                let action = mods.contains(.shift) && letter.key == "z" ? Selector(("redo:")) : letter.action
                if MainActor.assumeIsolated({ NSApp.sendAction(action, to: nil, from: nil) }) { return nil }
            }
            // ⌘1 to ⌘9 show that tab, ⌘1 Kilo's: by the key's code, so an input method never takes the digit.
            if mods == .command, let n = Self.digitKeys[event.keyCode] {
                let shown = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.sessions.indices.contains(n - 1) else { return false }
                    self.select(n - 1)
                    return true
                }
                return shown ? nil : event
            }
            guard event.keyCode == 48, mods.contains(.control), !mods.contains(.command) else { return event }
            MainActor.assumeIsolated { self?.step(mods.contains(.shift) ? -1 : 1) }
            return nil
        }
    }

    /// Whether a key went to Desk's window.
    static func isDesk(_ window: NSWindow?, _ desk: NSWindow?) -> Bool {
        guard let window, let desk else { return false }
        return window === desk
    }

    /// ⌘V's pictures and files, attached to the session's message: true when there were any, so the key goes no
    /// further. Text is left to the field.
    @discardableResult
    static func paste(into session: Session, from board: NSPasteboard = .general) -> Bool {
        guard !session.ended else { return false }
        let found = Attachment.fromPasteboard(board)
        session.attached += found
        return !found.isEmpty
    }

    /// The digit keys' codes, on a US layout, and their digits.
    private static let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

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
        // See-through: the conversation runs under the window's buttons, and `TopFade` blurs it there.
        window.titlebarAppearsTransparent = true
        // See-through before it is first shown: set later, the window keeps the square bottom corners of an opaque
        // shape it was first drawn with (12-09).
        window.isOpaque = false
        window.backgroundColor = .clear
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 480)
        // The tabs are Desk's own: the system's window tabs would add a second, empty pair of tab items.
        NSWindow.allowsAutomaticWindowTabbing = false
        let avatar = DeskAvatar()
        let hosting = NSHostingView(rootView: DeskRoot(tabs: tabs, avatar: avatar))
        // The window's toolbar is SwiftUI's: the tabs' button in its top-right corner.
        hosting.sceneBridgingOptions = [.toolbars]
        window.contentView = hosting
        window.delegate = self
        if !window.setFrameUsingName("Desk") { window.center() }
        window.setFrameAutosaveName("Desk")
        self.window = window
        Presence.shared.desk = window
        NSApp.mainMenu = DeskMenu.make(tabs: tabs)
        tabs.start()
        tabs.watchKeys(in: window)
        avatar.follow(DeskHost.followed)
        Notifier.shared.start()
        DeskAbout.warnIfMismatched()
        // For CI's picture of the About panel.
        if ProcessInfo.processInfo.environment["ZYX_DESK_ABOUT"] != nil { DeskAbout.show() }
    }

    /// The window's title, which no one sees.
    static let title = "Desk"

    /// The close button hides the window; the sessions go on.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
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

/// The window's content: the conversation on screen, and the tabs in a column on the right, which shows and hides.
@available(macOS 26, *)
struct DeskRoot: View {
    let tabs: Tabs
    let avatar: DeskAvatar
    @AppStorage("desk.textSize") private var textSize = Double(Mono.size)
    /// System, light or dark, as /theme sets it.
    @AppStorage("desk.theme") private var theme = "system"

    var body: some View {
        ZStack {
            if let session = tabs.current {
                ChatView(session: session, tabs: tabs).id(session.id)
            } else {
                // Until kilod tells the tabs: the zyx mark breathing, gone once the first tab is there.
                Breathing().transition(.opacity)
            }
        }
        .animation(.smooth, value: tabs.current == nil)
        // The tabs on top, when the person picked it: a row under the window's top bar, the conversation under it.
        .safeAreaInset(edge: .top, spacing: 0) {
            if tabs.onTop, !tabs.sessions.isEmpty { TabsRow(tabs: tabs).transition(.move(edge: .top).combined(with: .opacity)) }
        }
        .animation(.smooth(duration: 0.3), value: tabs.onTop)
        .font(Mono.font(textSize))
        .environment(\.textSize, textSize)
        .lineSpacing(textSize * 0.3)
        .navigationTitle("")
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .overlay(alignment: .top) { TopFade() }
        // The tabs come in from the right, from the one button in the window's top-right corner, and float over the
        // conversation, which keeps its width (12-11, the owner): the window's buttons stand alone on the left.
        .overlay(alignment: .trailing) {
            if tabs.sidebar { TabsColumn(tabs: tabs).transition(.move(edge: .trailing).combined(with: .opacity)) }
        }
        .animation(.smooth(duration: 0.3), value: tabs.sidebar)
        .task(id: tabs.sidebar) {
            // The button counts the task list with the column hidden too: within seconds while it shows, less often else.
            while !Task.isCancelled {
                await tabs.readBoard()
                try? await Task.sleep(for: .seconds(tabs.sidebar ? 5 : 30))
            }
        }
        .task(id: tabs.sidebar) {
            // The Life page shows only in the column: read when it opens, then every 5 minutes while it shows.
            while tabs.sidebar, !Task.isCancelled {
                await tabs.readLife()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItem { TabsButton(tabs: tabs) }
        }
        .environment(avatar)
        // A video in a reply saves to Downloads.
        .environment(\.saveVideo, .downloads)
        .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
        .frame(minWidth: 640, minHeight: 480)
        .background(WindowGlass().ignoresSafeArea())
    }
}

/// The tabs over the right of the conversation, down to the composer: the list on glass, the conversation blurred under it, and the blur
/// fading out to the left over `ChatMetrics.tabsFade`, so the column has no edge. The faded part takes no clicks.
@available(macOS 26, *)
struct TabsColumn: View {
    let tabs: Tabs

    var body: some View {
        let fade = ChatMetrics.tabsFade, list = ChatMetrics.sidebar.ideal
        HStack(spacing: 0) {
            Color.clear.frame(width: fade).allowsHitTesting(false)
            DeskSidebar(tabs: tabs).frame(width: list)
        }
        .frame(maxHeight: .infinity)
        .background {
            Rectangle().fill(.ultraThinMaterial)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                             .init(color: .black, location: fade / (fade + list))],
                                     startPoint: .leading, endPoint: .trailing))
                // Its foot fades into the composer's own blur, with no line across.
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: ChatMetrics.tabsFoot)
                    }
                }
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
        // Above the composer: the bar is always in front, the whole of it (12-11, the owner).
        .padding(.bottom, tabs.bar)
    }
}

/// The one button in the window's top-right corner: it shows and hides the tabs and the task list under them. It reads
/// as the phone's does (issue #305): how many tasks wait on the person, in the accent color, and the system's sidebar
/// icon when none does.
@available(macOS 26, *)
struct TabsButton: View {
    let tabs: Tabs

    var body: some View {
        let waiting = tabs.board.tasks(in: .waiting).count
        Button { tabs.sidebar.toggle() } label: {
            if waiting > 0 {
                Text("\(waiting)")
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.numericText())
                    .animation(.smooth, value: waiting)
            } else {
                Image(systemName: "sidebar.right")
            }
        }
        .help("Tabs and tasks (⌃⌘S)")
        .accessibilityLabel(waiting > 0 ? "Tabs and tasks, \(waiting) waiting on you" : "Tabs and tasks")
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
            item("About \(name)", "", []) { DeskAbout.show() },
            .separator(),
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
            item("Toggle Sidebar", "s", [.command, .control]) { tabs.sidebar.toggle() },
            onTop(tabs),
            .separator(),
            item("Actual Size", "0") { zoom(nil) },
            item("Zoom In", "+") { zoom(1) },
            item("Zoom In", "=") { zoom(1) },
            item("Zoom Out", "-") { zoom(-1) },
        ]))
        let window = submenu("Window", [])
        let list = TabList(tabs: tabs)
        window.submenu?.delegate = list
        window.representedObject = list
        main.addItem(window)
        NSApp.windowsMenu = window.submenu
        return main
    }

    /// View > Tabs on Top: a check while the tabs are in the row on top.
    private static func onTop(_ tabs: Tabs) -> NSMenuItem {
        let row = item("Tabs on Top", "") {}
        let action = Action { [weak row] in
            tabs.onTop.toggle()
            row?.state = tabs.onTop ? .on : .off
        }
        row.target = action
        row.representedObject = action
        row.state = tabs.onTop ? .on : .off
        return row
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

    /// The Window menu: Minimize, the steps between tabs, then the open tabs by name, as Terminal lists its windows:
    /// each with its ⌘ digit up to 9 and a check on the one on screen. Made again each time it opens.
    @MainActor
    final class TabList: NSObject, NSMenuDelegate {
        let tabs: Tabs
        init(tabs: Tabs) { self.tabs = tabs }

        func menuNeedsUpdate(_ menu: NSMenu) {
            // The system adds the window's own row at the end: only the rows made here are made again.
            for item in menu.items where item.representedObject is Action || item.isSeparatorItem || item.tag == 1 {
                menu.removeItem(item)
            }
            let tabs = self.tabs
            var made: [NSMenuItem] = [
                DeskMenu.selector("Minimize", "m", #selector(NSWindow.performMiniaturize(_:))),
                .separator(),
                DeskMenu.item("Show Previous Tab", "[", [.command, .shift]) { tabs.step(-1) },
                DeskMenu.item("Show Next Tab", "]", [.command, .shift]) { tabs.step(1) },
                .separator(),
            ]
            for (i, session) in tabs.sessions.enumerated() {
                let row = DeskMenu.item(session.title, i < 9 ? "\(i + 1)" : "") { tabs.select(i) }
                row.state = i == tabs.selected ? .on : .off
                made.append(row)
            }
            made.append(.separator())
            for (i, row) in made.enumerated() {
                row.tag = 1
                menu.insertItem(row, at: i)
            }
        }
    }

    /// A menu item's action as a closure; the item keeps it alive.
    @MainActor
    final class Action: NSObject {
        let block: @MainActor () -> Void
        init(_ block: @escaping @MainActor () -> Void) { self.block = block }
        @objc func run() { block() }
    }
}

/// The zyx mark that breathes while Desk reaches kilod.
let launchMark: CGFloat = 64

/// The height of a tab and of the "+" beside them: Safari's, in its unified toolbar.
let tab: CGFloat = 34

/// The narrowest and widest a tab in the row on top grows (`TabsRow`): the tabs share the row, as Safari's do, and
/// scroll past the narrowest.
let tabNarrowest: CGFloat = 120
let tabWidest: CGFloat = 240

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

/// The conversation's rows, apart from the composer and the find bar around them: it reads the session alone, so
/// typing redraws none of it. `hit` is the row the find bar shows.
@available(macOS 26, *)
struct ChatRows: View, Equatable {
    let session: Session
    let hit: Int?
    let still: Bool

    nonisolated static func == (a: ChatRows, b: ChatRows) -> Bool {
        a.session === b.session && a.hit == b.hit && a.still == b.still
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            let (rows, reactions) = RowView.reacted(session.shown)
            let items = Item.group(rows)
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                // Bubbles in a run sit close; a new speaker starts a little further down.
                let last = i == items.count - 1 || items[i + 1].kind != item.kind
                let run = ChatRun(before: i > 0 && items[i - 1].kind == item.kind, after: !last)
                Group {
                    switch item {
                    case .one(let row):
                        VStack(alignment: .trailing, spacing: Space.tight) {
                            RowView(row: row, tail: last, hit: hit == row.id || session.flashed == row.id, run: run,
                                    reaction: reactions[row.id],
                                    reply: row.kind == .you || row.kind == .claude ? { session.reply(to: row) } : nil,
                                    go: { session.go(to: $0, from: row.id) })
                            if row.failed {
                                NotSentRow(.mac) { session.retry(row) } drop: { withAnimation(.snappy) { session.drop(row) } }
                                    .transition(.blurReplace)
                            }
                        }
                    case .steps(let steps):
                        StepsRow(steps.map(RowView.step), opened: steps.contains { $0.id == hit })
                    }
                }
                // The newest row leaves the room under it to `ChatEnd` alone.
                .layoutProbe("chat.item")
                .padding(.bottom, i == items.count - 1 ? 0 : last ? Space.section : Space.tight)
                .id(item.id)
                .transition(item.kind == .you
                            ? .scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity)
                            : .offset(y: 10).combined(with: .opacity))
            }
            // Between the person's message and Claude's first words, something should move.
            if session.working, session.ask == nil, !(rows.last?.live ?? false) {
                WorkingRow("Working")
                    .layoutProbe("chat.item")
                    .id("working")
                    .transition(.opacity)
            }
            // Room above the composer, the same after every message.
            ChatEnd()
        }
        // Rows come and go with the animation `followsBottom` sets on the scroll, so the scroll follows them.
        .environment(session.live)
    }
}

@available(macOS 26, *)
struct ChatView: View {
    let session: Session
    let tabs: Tabs
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.textSize) private var textSize
    /// The height the composer's words take, one line to eight.
    @State private var lineHeight: CGFloat = 18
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
        return session.shown.filter { $0.text.localizedCaseInsensitiveContains(finding) }.map(\.id)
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
                // Its own view: what is typed, found or opened in this one leaves the rows alone, so a key press
                // does not walk the whole conversation again.
                ChatRows(session: session, hit: hits.indices.contains(found) ? hits[found] : nil, still: still)
                    .equatable()
                    .padding(inset)
            }
            // A tab whose rows are still on their way says so, instead of showing nothing.
            .overlay {
                if session.reading { ProgressView().controlSize(.small).transition(.opacity) }
            }
            .animation(.easeOut(duration: 0.15), value: session.reading)
            // The system's edge draws a band here; `TopFade` fades it instead.
            .scrollEdgeEffectHidden(true, for: .top)
            .followsBottom($position, sends: sends, session: session, still: still)
            .onChange(of: hits.indices.contains(found) ? hits[found] : session.flashed) { _, id in
                guard let id else { return }
                // A row is scrolled to by its item: a step's is the steps it is in.
                let item = Item.group(session.shown).first { item in
                    switch item {
                    case .one(let row): row.id == id
                    case .steps(let steps): steps.contains { $0.id == id }
                    }
                }
                if let item { withAnimation { proxy.scrollTo(item.id, anchor: .center) } }
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                // The card, the mod's panel and the composer share one width.
                if let secret = session.secret, session.ask == nil {
                    FormCard(form: secret.form, send: session.fill, skip: session.declineSecret)
                } else if let ask = session.ask {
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
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tabs.bar = $0 }
            // What scrolls under the composer blurs away, as under the tabs.
            .background(alignment: .bottom) {
                Rectangle().fill(.ultraThinMaterial)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)],
                                         startPoint: .top, endPoint: .bottom))
                    .padding(.top, -edge)
                    // Only past the bottom edge: under the toolbar's safe area it would cover the whole window.
                    .ignoresSafeArea(edges: .bottom)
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
                RoundedRectangle(cornerRadius: ChatMetrics.concentric(bar / 2, inset: edge)).strokeBorder(Color.accentColor, lineWidth: 2)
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
            // Made-up tabs never run: their capture goes on at once.
            while !session.running, env["ZYX_DESK_SAMPLE"] == nil { try? await Task.sleep(for: .milliseconds(100)) }
            // `ZYX_DESK_ATTACH` lists files, split by commas, to send with that message.
            session.attached += (env["ZYX_DESK_ATTACH"] ?? "").split(separator: ",")
                .compactMap { Attachment.from(URL(fileURLWithPath: String($0))) }
            // A check's words never go to home: they would reach the person's own conversation.
            if let line = env["ZYX_DESK_PROMPT"], !line.isEmpty, !session.home { draft = line; send() }
            if let text = env["ZYX_DESK_DRAFT"] { draft = text }
            // A performance check types `ZYX_DESK_TYPE` letters a second into the words, and clears them each 40.
            if let rate = env["ZYX_DESK_TYPE"].flatMap(Double.init), rate > 0, env["ZYX_DESK_SAMPLE"] == "perf" {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1 / rate))
                    draft = draft.count >= 40 ? "" : draft + "字"
                    Perf.typed += 1
                }
            }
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
        MarkField(text: $draft, height: $lineHeight, attached: session.attached,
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
        if session.replying != nil { session.replying = nil; return true }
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

    /// The iPhone's composer (`ComposerBar`): one glass card with what is attached above, the words and the send
    /// button.
    private var box: some View {
        // What is attached waits above the bar, outside it, as big as before 12-10 (the owner found it too small inside).
        VStack(alignment: .leading, spacing: Space.small) {
            if !session.attached.isEmpty { attachments.layoutProbe("composer.attached") }
            composerBar
        }
        .animation(.snappy(duration: 0.2), value: session.replying)
    }

    private var composerBar: some View {
        ComposerBar {
            // The message this one answers, above the words, as the portal's composer shows it; Escape cancels it.
            if let quote = session.replying {
                QuoteBar(quote, words: .mac) { session.replying = nil }
                    .transition(.blurReplace)
            }
        } add: {
            EmptyView()
        } field: {
            composer.padding(.vertical, Space.tight).padding(.leading, Space.small)
        } send: {
            sendButton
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
        return RoundButton(systemImage: "arrow.up", label: "Send", filled: true, action: send)
            .disabled(empty)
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
        // `/model <name>` switches as the model panel does: kilod keeps the pick for the conversation. Typed into
        // Claude Code's terminal instead, a long conversation waits on a confirmation nobody sees.
        if case .panel(.model) = action, !argument.isEmpty {
            Task {
                let reply = await session.control("set_model", ["model": .string(argument)])
                session.note(reply.error.map { "Could not switch to \(argument): \($0)" } ?? "Claude answers with \(argument) from now on.")
            }
            return
        }
        // A panel command with an argument, such as `/effort high`, goes to Claude Code when it takes it.
        if case .panel = action, !argument.isEmpty,
           session.commands.contains(where: { $0.name == name && DeskCommand.table[name]?.about != $0.description }) {
            session.send(line)
            return
        }
        run(name, argument, action)
    }

    /// Does what a command asks, where Claude Code's headless mode would not.
    private func run(_ name: String, _ argument: String, _ action: DeskCommand.Action) {
        switch action {
        // kilod keeps the session's Claude Code: what would start another one from here does not apply.
        case .local(.restart), .local(.fork), .local(.addDir), .local(.btw), .terminal:
            session.note("/\(name) is not available for a session \(session.host) keeps.")
        case .panel(let page):
            panel = page
        case .control(let subtype):
            Task {
                let reply = await session.control(subtype)
                session.note(reply.error.map { "/\(name) failed: \($0)" } ?? "/\(name): done.")
            }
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
            case .restart, .fork, .btw, .addDir:
                break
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
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay(alignment: .topTrailing) {
                        Button { session.attached.removeAll { $0.id == item.id } } label: {
                            Image(systemName: "xmark.circle.fill").font(.callout).symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .padding(2)
                        .help("Remove")
                    }
                    .help(item.name)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
        }
        .scrollIndicators(.never)
    }

    /// The height of a thumbnail in the composer: about 2 lines of words, so a picture adds little to the bar.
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

    /// The item's place in the list. A message and the steps that begin at a row of the same number are 2 items:
    /// the case keeps them apart, never arithmetic on the number (#302).
    enum ID: Hashable { case one(Int), steps(Int) }
    var id: ID {
        switch self {
        case .one(let row): .one(row.id)
        case .steps(let rows): .steps(rows[0].id)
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

/// The conversation in the iPhone's bubbles (`ChatBubble`): the person's on the right in a light blue wash, Claude's
/// on the left in gray; its thinking and tools are steps (`StepRow`), the same as on the phone.
@available(macOS 26, *)
struct RowView: View {
    let row: Session.Row
    let tail: Bool
    /// The row ⌘F found: outlined in the accent color.
    var hit = false
    /// Its place in a run of bubbles from one side, which shapes its corners.
    var run: ChatRun = .alone
    /// For the person's message, the emoji Kilo reacted to it with.
    var reaction: String?
    /// Starts a reply to this row: a button beside its bubble on hover, and Reply in its menu. Nil for a row that
    /// answers nothing (a step, a note).
    var reply: (() -> Void)? = nil
    /// Goes to the message this row's quote names.
    var go: (Quote) -> Void = { _ in }
    @Environment(\.textSize) private var textSize

    /// Kilo's words as the phone shows them: without `@Loki` (`Transcript.forPerson`), and its reactions (`Reaction`) moved onto the person's messages they answer, by row id; words left with
    /// nothing but a reaction go, unless still being written.
    /// The live reply as it shows: without `@Loki` and its reaction block.
    static func shownWords(_ text: String) -> String { split(text).rest }

    /// Kilo's words for the person without `@Loki`, and the reaction block taken out of them.
    private static func split(_ text: String) -> (emoji: String?, rest: String) {
        Reaction.split(Transcript.forPerson(text) ?? text)
    }

    /// `split` for a finished row, worked out once: each piece of a reply walks every row, and parsing all of them
    /// again was 39% of the main thread while one streamed (Time Profiler, 12-10).
    private static var splits: [String: (emoji: String?, rest: String)] = [:]
    private static func splitOnce(_ text: String) -> (emoji: String?, rest: String) {
        if let known = splits[text] { return known }
        if splits.count > 4000 { splits = [:] }
        let worked = Self.split(text)
        splits[text] = worked
        return worked
    }

    static func reacted(_ rows: [Session.Row]) -> ([Session.Row], [Int: String]) {
        // Each call walks every row: the performance check counts them.
        Perf.rows += 1
        var shown: [Session.Row] = []
        var reactions: [Int: String] = [:]
        for var row in rows {
            guard row.kind == .claude else { shown.append(row); continue }
            // Kilo's words for the person in a turn they did not begin open with `@Loki`: the phone shows them
            // without it, and so does the Mac.
            let (emoji, rest) = row.live ? split(row.text) : Self.splitOnce(row.text)
            guard let emoji else { row.text = rest; shown.append(row); continue }
            if let you = shown.last(where: { $0.kind == .you }) { reactions[you.id] = emoji }
            if rest.isEmpty && !row.live { continue }
            var kept = row
            kept.text = rest
            shown.append(kept)
        }
        return (shown, reactions)
    }

    /// The person's words, each mark for a picture read as "圖片2" in the accent color, as the composer shows it
    /// (`markedWords`, shared with the iPhone).
    /// A paragraph at a time, apart as Kilo's blocks are (`ChatParagraphs`).
    private var marked: some View {
        ChatParagraphs(row.text, gap: ChatMetrics.blockGap(size: textSize, lineSpacing: Markdown.lineSpacing(textSize))) {
            markedWords($0)
        }
    }

    /// The files and words the person sent.
    private var sent: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            ForEach(row.files, id: \.self) { name in
                Label(name, systemImage: "doc").foregroundStyle(.secondary)
            }
            if !row.text.isEmpty { marked.textSelection(.enabled) }
        }
    }

    var body: some View {
        switch row.kind {
        case .you:
            // As the person sent it, one bubble as on the phone (`PhotoMessage`): the pictures on top, edge to edge
            // and cut by the bubble's corners, then the files and words.
            let words = !row.files.isEmpty || !row.text.isEmpty
            // The message it answers, above it, as the portal's chat shows it: a click goes there.
            VStack(alignment: .trailing, spacing: Space.tight) {
                if let quote = row.quote {
                    QuoteLine(quote, words: .mac) { go(quote) }
                }
                Group {
                    if row.pictures.isEmpty {
                        ChatBubble(.person, run: run, hit: hit) { sent }
                    } else {
                        PhotoMessage(.person, run: run, hit: hit, aspects: row.pictures.map { $0.size.width / max($0.size.height, 1) }) { index in
                            Image(nsImage: row.pictures[index]).resizable().scaledToFill()
                        } words: {
                            if words { sent }
                        }
                    }
                }
                .replyable(.person, reply)
                .chatReaction(reaction)
            }
            .chatSide(.person)
        case .claude:
            if !row.live, let blocks = Reply.blocks(row.text) {
                // Words with `kilo` blocks, as the phone shows them: each run of words a bubble, each block a card
                // as wide as the conversation.
                RichReply(blocks: blocks) { words in
                    ChatBubble(.claude, hit: hit) { Markdown(text: words, trail: false) }
                        .chatSide(.claude)
                }
                .replyable(.claude, row.live ? nil : reply)
            } else {
                ChatBubble(.claude, run: run, hit: hit) {
                    ReplyWords(row: row)
                }
                    .replyable(.claude, row.live ? nil : reply)
                    .chatSide(.claude)
            }
        case .note:
            // Desk's own line: quiet, on the conversation's edge, no bubble.
            Text(LocalizedStringKey(row.text))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.leading, Space.small)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
                .padding(.horizontal, Space.large)
                .chatSide(.claude)
        case .thinking, .tool:
            StepRow(Self.step(row))
        }
    }

    /// A thinking or tool row as a step: what the phone shows the same way.
    static func step(_ row: Session.Row) -> ChatStep {
        if row.kind == .thinking {
            let title = row.live ? "Thinking" : row.took.map { $0 >= 1 ? "Thought for \(Int($0.rounded()))s" : "Thought" } ?? "Thought"
            return ChatStep(id: "\(row.id)", name: title, state: row.live ? .running : .done, body: row.text, thinking: true)
        }
        let state: ChatStep.State = switch row.state {
        case .running: .running
        case .done: .done
        case .failed: .failed
        }
        let output = row.output.isEmpty ? (state == .running ? "" : "No output") : row.output
        // The command itself shows here, behind the disclosure, never on the line.
        let body = row.input.isEmpty || row.input == row.text ? output : "$ \(row.input)" + (output.isEmpty ? "" : "\n\n\(output)")
        return ChatStep(id: "\(row.id)", name: row.tool, detail: row.text, state: state, body: body)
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

/// What scrolls under the window's buttons blurs in by degrees, sharp below and most blurred at the top edge, as the
/// phone's conversation fades under its bar: no line and no solid bar. The buttons float over it.
@available(macOS 26, *)
struct TopFade: View {
    var body: some View {
        Rectangle().fill(.ultraThinMaterial)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.85), location: 0.45),
                                         .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(height: ChatMetrics.topFade)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A reply's words. While it is written they come from `LiveWords`, read here alone, so a piece redraws this bubble
/// and not the list; the same `Streamed` carries on when the reply is done, so its letters keep catching up.
@available(macOS 26, *)
struct ReplyWords: View {
    let row: Session.Row
    @Environment(LiveWords.self) private var live: LiveWords?

    var body: some View {
        Streamed(text: row.live ? RowView.shownWords(live?.text ?? row.text) : row.text, live: row.live)
    }
}

/// A conversation's scroll: what the person sends takes it to the bottom, and while it is at the bottom it follows
/// what is written; scrolled up, it stays put until the person scrolls back down.
///
/// It follows by measure, not by the scroll's anchor: whenever the content or the room for it changes while
/// following, it goes to the bottom at once. Whether it follows changes only when the person scrolls (12-10: #203
/// moved the rows' spring onto the rows, and the anchor alone stopped following the rows that sprang in; on a slower
/// Mac it stopped short of a row added right after a send).
struct FollowsBottom: ViewModifier {
    @Binding var position: ScrollPosition
    /// Grows with each message the composer sends.
    let sends: Int
    let session: Session
    let still: Bool
    @State private var following = true
    @State private var scrolling = false
    /// The last look at the bottom, once the content has stopped changing.
    @State private var check: Timer?

    /// What the bottom depends on: the content's height and the room the scroll has for it; and how far
    /// the end is below what shows.
    private struct Extent: Equatable {
        let content: CGFloat
        let room: CGFloat
        let gap: CGFloat

        var near: Bool { gap <= Space.section }
    }

    /// Within a short way of the end counts as at the end.
    private static func atEnd(_ geometry: ScrollGeometry) -> Bool { extent(geometry).near }

    private static func extent(_ geometry: ScrollGeometry) -> Extent {
        Extent(content: geometry.contentSize.height,
               room: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom,
               gap: max(0, (geometry.contentSize.height - geometry.visibleRect.maxY).rounded()))
    }

    func body(content: Content) -> some View {
        let count = session.shown.count
        content
            .defaultScrollAnchor(.bottom)
            .scrollPosition($position)
            .animation(still ? .easeOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0.15), value: count)
            .animation(.easeOut(duration: 0.2), value: session.working)
            .onScrollGeometryChange(for: Extent.self, of: Self.extent) { before, now in
                guard scrolling else {
                    if following, before.content != now.content || before.room != now.room {
                        position.scrollTo(edge: .bottom)
                        settle()
                    }
                    return
                }
                // The person's fingers move it, or it glides on: nothing moves under them, and whether they are at the
                // end is theirs alone to change. What arrives meanwhile moves the end away, which is not their
                // scrolling (#302: a reply that came then stayed under the composer), so that part is taken out.
                let up = (now.gap - before.gap) - (now.content - before.content) + (now.room - before.room)
                let stays = now.near || ((following || before.near) && up <= 2)
                if following != stays { following = stays }
            }
            .onScrollPhaseChange { _, phase, context in
                switch phase {
                case .interacting, .decelerating:
                    if !scrolling { following = Self.atEnd(context.geometry) }
                    scrolling = true
                case .idle:
                    // Where the person left it decides: at the end it follows again, past what came meanwhile; above
                    // it stays put.
                    guard scrolling else { break }
                    scrolling = false
                    if following || Self.atEnd(context.geometry) { follow() }
                default:
                    break
                }
            }
            // What the person sends takes the view to the bottom, which then follows what Claude writes.
            .onChange(of: sends) { follow() }
            .onChange(of: count) { if session.shown.last?.kind == .you { follow() } }
            // A tap on a quote goes back to its message: that leaves the end, as the person's own scroll does, so
            // what Claude writes next does not pull the view down again.
            .onChange(of: session.flashed) { _, id in if id != nil { check?.invalidate(); following = false } }
    }

    private func follow() {
        following = true
        position.scrollTo(edge: .bottom)
        settle()
    }

    /// Goes to the bottom once more when the content has been still for half a second, with no animation. The lazy
    /// stack measures rows as they come into view, so the content's height changes while the scroll's spring is on its
    /// way, and the last change is not always reported: the scroll then rests about 50 points short (#262).
    private func settle() {
        check?.invalidate()
        // A run-loop timer, not a main-actor task: it also fires while the main thread spins its run loop, as the
        // on-screen tests do (a task would wait until the test returns).
        nonisolated(unsafe) let modifier = self
        check = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
            MainActor.assumeIsolated { modifier.again() }
        }
    }

    private func again() {
        guard following, !scrolling else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { position.scrollTo(edge: .bottom) }
    }
}

extension View {
    func followsBottom(_ position: Binding<ScrollPosition>, sends: Int, session: Session, still: Bool) -> some View {
        modifier(FollowsBottom(position: position, sends: sends, session: session, still: still))
    }
}
