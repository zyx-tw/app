import AppKit
import Chat
import Observation
import ZyxKit
import Chat

/// The words of the reply being written, apart from `Session.rows`: a piece changes only the bubble that reads them,
/// not the list of rows, whose every view SwiftUI would otherwise check again (WWDC25 306; #207).
@MainActor @Observable
final class LiveWords {
    var text = ""
}

/// One of kilod's tabs, followed in `stream-json` through kilod's socket on `DeskHost.followed`.
@MainActor @Observable
final class Session: Identifiable {
    let id = UUID()
    /// The live reply's words; its row in `rows` keeps its first piece until the reply is done.
    @ObservationIgnored let live = LiveWords()
    struct Row: Identifiable {
        /// A note is Desk's own line in the conversation: what a command did, or why it does nothing here.
        enum Kind { case you, claude, thinking, tool, note }
        let id: Int
        let kind: Kind
        /// The message, the thinking, or for a tool the one input that says what it does.
        var text: String
        var tool = ""
        var toolID = ""
        /// For a tool, the whole of what it was given (a command), shown only when the step opens.
        var input = ""
        var output = ""
        var state = ToolState.running
        /// Still being written: the reply or the thinking grows as its pieces arrive.
        var live = false
        /// When the row began, and for thinking how long it took.
        var began = Date.now
        var took: TimeInterval?
        /// For the person's message, the id Claude Code recorded it under: where /rewind goes back to.
        var uuid = ""
        /// For the person's message, the earlier message it answers (`Quote`), taken out of its words.
        var quote: Quote?
        /// For the person's message, the pictures as they are shown (`Thumbnail`), the bytes they were sent as, and
        /// the names of the files sent with it.
        var pictures: [NSImage] = []
        var originals: [Data] = []
        var files: [String] = []
        /// For a message in the outbox that did not go, or that nothing was heard of: it says so, with a retry.
        var failed = false
    }

    /// What a window learns from a session: a turn ended, Claude asks before a tool, or the conversation
    /// to reopen at the next launch changed.
    enum Event { case done, ask, moved }
    /// Where the events go: the tabs, which notify and remember.
    static var watch: ((Session, Event) -> Void)?

    enum ToolState { case running, done, failed }

    struct Ask: Identifiable {
        let id: String
        let tool: String
        let summary: String
        let input: JSON
        /// AskUserQuestion's questions, answered in a form as on the phone. Nil for any other tool.
        var form: RemoteForm? {
            guard tool == "AskUserQuestion" else { return nil }
            return RemoteForm(asking: input["questions"]?.any as? [[String: Any]] ?? [])
        }
    }

    private(set) var rows: [Row] = []
    private(set) var ask: Ask?
    /// A form for secrets kilod holds for this tab, read from its screen: it never comes on the stream, and its
    /// values go back on the socket alone, never into the rows.
    var secret: SecretForm?
    /// A read of the tab's screen for one is under way.
    private var looking = false

    struct SecretForm: Equatable {
        let form: RemoteForm
        /// The mark of the screen it was read from: an answer names it, so it never fills a form nobody saw.
        let seen: String
    }
    private(set) var panel: InkNode?
    private(set) var working = false
    private(set) var model = ""
    /// The slash commands the composer offers: Claude Code's, with what each does, and Desk's own.
    private(set) var commands: [SlashCommand] = DeskCommand.catalog([])
    /// Claude Code's id for this conversation, from its first message.
    private(set) var sessionID = ""
    /// The shells, monitors and subagents running beside the conversation.
    private(set) var tasks: [BackgroundTask] = []
    /// Counts the asks to show those tasks, from the tab's badge: the conversation opens its Tasks panel on each.
    var tasksAsked = 0
    /// Pictures and files in the composer, waiting to be sent. A file's first page comes in once Quick Look draws it.
    var attached: [Attachment] = [] { didSet { drawPages() } }
    @ObservationIgnored private var drawn: Set<UUID> = []
    /// How many attachments this session has numbered: `[image 3]` stays `[image 3]` while others come and go.
    @ObservationIgnored var tagged = 0

    private func drawPages() {
        for item in attached {
            guard case .file(let url) = item.kind, !drawn.contains(item.id) else { continue }
            drawn.insert(item.id)
            Task { @MainActor in
                guard let page = await Attachment.page(url),
                      let i = attached.firstIndex(where: { $0.id == item.id }) else { return }
                attached[i].preview = page
            }
        }
    }
    /// The message the next one answers, while a reply is being written: shown above the field, and sent before the
    /// words (`Quote.wrap`).
    var replying: Quote?
    /// The row a click on a quote went to: it flashes in the accent color for a moment, and the conversation scrolls to it.
    private(set) var flashed: Int?

    /// Starts a reply to a row of the conversation, as it shows.
    func reply(to row: Row) {
        replying = Quoting.quote(row.text, fromKilo: row.kind == .claude, picture: !row.pictures.isEmpty)
    }

    /// Flashes the latest row before `from` that a quote names; a message the conversation no longer holds (a
    /// compaction, a cleared conversation) is not found, and nothing moves.
    func go(to quote: Quote, from id: Int) {
        let rows = RowView.reacted(shown).0
        let end = rows.firstIndex { $0.id == id } ?? rows.endIndex
        guard let target = rows[..<end].last(where: { row in
            (row.kind == .you || row.kind == .claude)
                && Quoting.names(quote, text: row.text, fromKilo: row.kind == .claude, picture: !row.pictures.isEmpty)
        }) else { return }
        flashed = target.id
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if flashed == target.id { flashed = nil }
        }
    }

    /// What the person sent, oldest first, for Up and for Escape twice.
    var sent: [String] { shown.filter { $0.kind == .you }.map(\.text) }
    private(set) var ended = false
    /// What the person will likely type next: Claude's guess after a turn, or one of Claude Code's examples at the start.
    private(set) var suggestion = ["fix typecheck errors", "how does this project work?", "write a test for the last change",
                                   "how do I log an error?"].randomElement()!

    /// The host whose kilod keeps this session in one of its tabs: Desk only follows it, beside the phone.
    let host: String
    /// The name the host lists the conversation under, which a rename there changes. Its Claude Code may not run
    /// there now (`asleep`): it starts when the person first says or asks something.
    var named: String?
    /// What runs in it when it is not Claude Code, as kilod lists it: `codex`.
    var engine: String?
    /// The permission mode its Claude Code runs in, as kilod lists it; nil from a kilod that ran every tab bypassed.
    var permissionMode: String?
    /// Whether this is the home conversation: its tab stays first, cannot be closed and is named `DeskHost.homeTab`.
    var home = false
    private(set) var asleep: Bool
    /// Whether the session was started here: it may wait until its tab is first shown.
    private(set) var started = false
    /// Whether Claude Code was asked what it offers. A session that sleeps is not, so it stays asleep.
    private var greeted = false
    /// A session reads the conversation the host kept before it takes what comes live: the lines that
    /// come meanwhile wait here, and so does what the person sends.
    private var loading = false
    private var loads = 0
    private var held: [String] = []
    private(set) var folder: String
    /// For a rewound conversation, the message it goes back to before: the earlier rows stop there.
    let before: String?
    /// The tab's name: the host's name for the conversation, else its first message, or "New Session" until there is
    /// one.
    var title: String {
        if home, let name = DeskHost.homeTab { return name }
        if let named, !named.isEmpty { return named }
        guard let first = shown.first(where: { $0.kind == .you }) else { return named ?? "New Session" }
        let text = first.text.isEmpty ? first.files.first ?? "Image" : first.text
        return text.split(separator: "\n").first.map(String.init) ?? text
    }
    /// Where the session runs, as the tab's tooltip shows it.
    var place: String { "\(host):\(folder)" }
    /// The connection to kilod, through the host's one tunnel (`Tunnel`).
    private var link: FileHandle?
    /// Each connection made counts up: the end of an older one says nothing about the one now.
    private var linked = 0
    /// Lines written while the connection is still being made: they go once it is there.
    private var unsent: [Data] = []
    private var buffer = Data()
    /// The person closed the tab, and the line that says the connection is being made again.
    private var stopped = false
    private var lost: Int?
    private var next = 0
    /// The row number of each message kilod named.
    @ObservationIgnored private var numbers: [String: Int] = [:]
    private var panelAsked = false
    private var described = false
    private var waiting: [String: CheckedContinuation<(body: JSON, error: String?), Never>] = [:]
    private static let client = "zyx-desk"
    /// The panel's width in cells, from the window: mods fit their panels to it.
    private(set) var columns = 120

    /// Whether Claude Code is running and takes messages and control requests.
    var running: Bool { link != nil }

    /// kilod's tab `id`, on the host Desk follows.
    init(_ id: String, before: String? = nil, named: String? = nil, asleep: Bool = false) {
        host = DeskHost.followed
        folder = "~"
        sessionID = id
        self.before = before
        self.named = named
        self.asleep = asleep
    }

    /// Starts the session if its tab is shown for the first time, or follows it again after it rested.
    func wake() {
        shownAt = Date()
        if resting {
            resting = false
            // Its kept rows stay on screen while the new ones are read.
            refresh = !rows.isEmpty
            buffer = Data()
            greeted = false
            panelAsked = false
            // Followed again while it rested (#422): its rows may be gone, so it follows and reads them anew.
            if started { unlink(); started = false }
        }
        guard !started else { return }
        start()
    }

    /// A followed tab off screen with nothing under way lets go of its connection and its rows after a while: they
    /// hold most of the app's memory. `wake` follows it again and reads the rows back from the host.
    private(set) var resting = false
    /// Since when the tab has had nothing under way, while it is off screen.
    @ObservationIgnored var quietSince: Date?
    /// Nothing under way: no turn, no question, no work in the background, no rows still being read.
    var quiet: Bool { started && !resting && !working && ask == nil && tasks.isEmpty && !loading && outbox.isEmpty }

    /// When the tab was last shown: the tabs shown last keep their rows while they rest.
    @ObservationIgnored var shownAt = Date.distantPast
    /// Rested with its rows kept: they are read again, and replaced at once, when it wakes.
    @ObservationIgnored private var refresh = false
    /// The rows are still on their way, and there are none to show meanwhile.
    var reading: Bool { rows.isEmpty && started && !ended && (loading || link == nil) }

    /// Lets go of the connection; `keep` false lets go of the rows too, also of a tab already resting.
    func rest(keep: Bool) {
        if resting {
            if !keep, !rows.isEmpty { rows = []; typed = [:] }
            return
        }
        guard quiet else { return }
        resting = true
        started = false
        quietSince = nil
        unlink()
        // Its note of the lost connection goes too: `wake` reads the conversation again anyway.
        if let lost { rows.removeAll { $0.id == lost }; self.lost = nil }
        panel = nil
        if !keep { rows = []; typed = [:] }
    }

    /// Follows the tab: kilod keeps its Claude Code.
    func start() {
        started = true
        guard !sessionID.isEmpty else { ended = true; return }
        follow()
    }

    /// Asks Claude Code what it offers, and attaches this window as a surface, so mods draw for it.
    private func greet() {
        guard !greeted else { return }
        greeted = true
        write(StreamInput.initialize(id: "init"))
        write(StreamInput.attach(id: "attach", client: Self.client, columns: columns, rows: 40))
        askPanel()
    }

    /// Follows the tab kilod keeps: a connection through the tunnel says which tab, then reads its rows, and
    /// greets Claude Code if it runs, once kilod says it is there (`attached`).
    private func follow() {
        linked += 1
        let turn = linked
        Task {
            let made = await Kilod.link(host)
            // Stopped, rested or made again while it was being made.
            guard turn == linked, started, !stopped else { try? made?.close(); return }
            guard let made else { gone(); return }
            made.readabilityHandler = { [weak self] handle in
                // A failed read is a lost connection too, like its end.
                let data = handle.nextChunk() ?? Data()
                if data.isEmpty { handle.readabilityHandler = nil }
                Task { @MainActor in
                    guard let self, turn == self.linked else { return }
                    if data.isEmpty { self.unlink(); self.gone() } else { self.receive(data) }
                }
            }
            link = made
            try? made.write(contentsOf: Kilod.line(["attach": sessionID]))
            for line in unsent { try? made.write(contentsOf: line) }
            unsent = []
        }
    }

    /// Closes the connection to kilod, which kilod takes as this window leaving the tab.
    private func unlink() {
        linked += 1
        link?.readabilityHandler = nil
        try? link?.close()
        link = nil
        unsent = []
    }

    /// The way to the tab was lost, or the tab was closed.
    private func gone() {
        working = false
        for (_, done) in waiting { done.resume(returning: (.null, "The session has ended.")) }
        waiting = [:]
        // Let go on purpose: `wake` follows it again.
        if resting { return }
        // The session goes on at the host: only the way to it was lost.
        if !stopped, !ended { reconnect(after: 3) } else { ended = true }
    }

    func resize(columns: Int) {
        guard columns > 20, columns != self.columns else { return }
        self.columns = columns
        guard running else { return }
        panelAsked = false
        askPanel()
    }

    func stop() {
        stopped = true
        unlink()
    }

    /// Follows the session again once the way to its host is back: the host restarted, or the network dropped.
    /// What was said meanwhile is read from the conversation the host kept.
    private func reconnect(after seconds: Double) {
        if lost == nil { lost = note("Lost the connection to \(host). Trying again…") }
        // A rest or a wake in the meantime makes or drops the connection itself: this try is then not wanted. Started
        // on a tab that rested, it followed the tab again unseen, and the next rest took its rows while it stayed
        // followed, so showing the tab read nothing back (#422).
        let turn = linked
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !stopped, !ended, !resting, turn == linked else { return }
            buffer = Data()
            greeted = false
            panelAsked = false
            ask = nil
            start()
        }
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !ended else { return }
        greet()
        let uuid = UUID().uuidString.lowercased()
        suggestion = ""
        working = true
        // A command leaves no words of its own in the conversation to wait for, and must never run twice: it is a
        // row at once, and goes once.
        if text.hasPrefix("/") {
            add(.you, text)
            if let row = rows.last { typed[uuid] = row.id }
            write(StreamInput.message(text, uuid: uuid))
            return
        }
        // The message it answers goes first, as a tag Kilo reads and the conversation shows above the bubble.
        let quote = takeReply(for: text)
        post(text, line: StreamInput.message(Quote.wrap(text, quote), uuid: uuid), uuid: uuid) { $0.quote = quote }
    }

    /// The reply being written, let go as its message is sent: nil for words a quote cannot sit above (`Quote.wrap`).
    private func takeReply(for words: String) -> Quote? {
        defer { replying = nil }
        return Quote.wrap(words, replying) == words ? nil : replying
    }

    /// Sends the words with what is attached: pictures in the message, other files copied to the machine first and
    /// named in it by their path there.
    func send(_ text: String, with attachments: [Attachment]) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ended, !text.isEmpty || !attachments.isEmpty else { return }
        guard !attachments.isEmpty else { send(text); return }
        greet()
        var images: [(mediaType: String, data: Data)] = []
        var pictures: [NSImage] = []
        var originals: [Data] = []
        var paths: [String] = []
        var names: [String] = []
        working = true
        for attachment in attachments {
            switch attachment.kind {
            case .picture(let type, let data):
                images.append((type, data))
                if let shown = Thumbnail.of(data) ?? attachment.preview {
                    pictures.append(shown)
                    originals.append(data)
                }
            case .file(let url):
                guard let path = await Host.upload(url, to: host) else {
                    note("Could not copy \(attachment.name) to \(host).")
                    working = false
                    attached = attachments
                    return
                }
                paths.append(path)
                names.append(attachment.name)
            }
        }
        let quote = takeReply(for: text)
        let words = Quote.wrap(AttachedFiles.message(text, paths: paths), quote, typed: text)
        // Replayed, the message comes back with other words (paths, Claude Code's own marks for the pictures): the
        // row matches it by the id it was sent with.
        let uuid = UUID().uuidString.lowercased()
        suggestion = ""
        post(text, line: StreamInput.message(words, images: images, uuid: uuid), uuid: uuid) {
            $0.pictures = pictures; $0.originals = originals; $0.files = names; $0.quote = quote
        }
    }

    // MARK: The outbox

    /// The person's messages the conversation does not hold yet, in the order they were sent. They show after every
    /// row of the conversation (`shown`), never among them: the conversation's order is kilod's alone. Each carries
    /// the id it was sent with, and leaves once the conversation holds that id.
    private(set) var outbox: [Row] = []
    /// What the conversation shows: kilod's rows in kilod's order, then what is still on its way.
    var shown: [Row] { outbox.isEmpty ? rows : rows + outbox }
    /// How each message in the outbox goes, by its id.
    private struct Going {
        let line: String
        /// The connection it last went on.
        var on: Int?
        /// Counts its sends: the wait for word of an earlier one says nothing about this one.
        var tries = 0
        /// It was typed into Claude Code and never seen taken: kilod takes its id no more.
        var spent = false
    }
    @ObservationIgnored private var lines: [String: Going] = [:]
    /// Commands sent from here, by the id they were sent with: their rows.
    @ObservationIgnored private var typed: [String: Int] = [:]
    /// How long nothing may be heard of a message before it says so.
    @ObservationIgnored var patience: Duration = .seconds(120)

    /// Puts a message in the outbox and sends it.
    private func post(_ text: String, line: String, uuid: String, _ fill: (inout Row) -> Void = { _ in }) {
        var row = Row(id: number(uuid), kind: .you, text: text)
        row.uuid = uuid
        fill(&row)
        outbox.append(row)
        lines[uuid] = Going(line: line)
        flush()
        watch(uuid)
    }

    /// Sends what waits in the outbox and has not gone on this connection. After a lost connection a message goes
    /// again under its own id: kilod takes an id once.
    private func flush() {
        guard link != nil, !loading else { return }
        for row in outbox where !row.failed {
            guard let one = lines[row.uuid], one.on != linked else { continue }
            lines[row.uuid]?.on = linked
            write(one.line)
        }
    }

    /// Says so when nothing was heard of a message for a while.
    private func watch(_ uuid: String) {
        guard let tries = lines[uuid]?.tries else { return }
        Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            guard let self, lines[uuid]?.tries == tries else { return }
            fail(uuid)
        }
    }

    /// A message did not go, or nobody knows that it did: it stays at the end, with a retry.
    private func fail(_ uuid: String, spent: Bool = false) {
        if spent { lines[uuid]?.spent = true }
        if let i = outbox.firstIndex(where: { $0.uuid == uuid }) { outbox[i].failed = true; return }
        guard let id = typed.removeValue(forKey: uuid), let i = rows.firstIndex(where: { $0.id == id }) else { return }
        var row = rows.remove(at: i)
        row.uuid = uuid
        row.failed = true
        lines[uuid] = Going(line: StreamInput.message(row.text, uuid: uuid), spent: spent)
        outbox.append(row)
    }

    /// Sends a message that did not go again: under the same id, so it is never taken twice, or under a new one when
    /// kilod already let the first go.
    func retry(_ row: Row) {
        guard let i = outbox.firstIndex(where: { $0.uuid == row.uuid }), let old = lines.removeValue(forKey: row.uuid) else { return }
        let uuid = old.spent ? UUID().uuidString.lowercased() : row.uuid
        lines[uuid] = Going(line: old.line.replacingOccurrences(of: row.uuid, with: uuid), tries: old.tries + 1)
        outbox[i].uuid = uuid
        outbox[i].failed = false
        working = true
        flush()
        watch(uuid)
    }

    /// Lets go of a message that did not go.
    func drop(_ row: Row) {
        outbox.removeAll { $0.uuid == row.uuid }
        lines[row.uuid] = nil
    }

    /// Takes a message out of the outbox, once the conversation holds it.
    @discardableResult
    private func arrived(_ uuid: String) -> Row? {
        lines[uuid] = nil
        guard let i = outbox.firstIndex(where: { $0.uuid == uuid }) else { return nil }
        var row = outbox.remove(at: i)
        row.failed = false
        return row
    }

    /// A line of Desk's own in the conversation.
    @discardableResult
    func note(_ text: String) -> Int {
        add(.note, text)
        return next
    }

    /// Changes what a note says, once what it waits for has come.
    func renote(_ id: Int, _ text: String) {
        if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].text = text }
    }

    /// Sends a control request and waits for Claude Code's answer: its body, or why it failed.
    func control(_ subtype: String, _ fields: [String: JSON] = [:]) async -> (body: JSON, error: String?) {
        guard running else { return (.null, "The session has ended.") }
        greet()
        next += 1
        let id = "desk-\(next)"
        return await withCheckedContinuation { done in
            waiting[id] = done
            write(StreamInput.control(id: id, subtype, fields))
        }
    }

    /// Stops Claude's turn, as Escape does in the terminal.
    /// Takes back the person's message `row`: the conversation goes on from just before it, under the same id, and
    /// the session that carries it on is returned for this tab. Claude Code resumes at the record before the message
    /// (`--resume-session-at`); kilod does that for every client. Nil, with a note, when the
    /// message cannot be found in the conversation's file.
    func withdraw(_ row: Row) async -> Session? {
        guard !row.uuid.isEmpty, !sessionID.isEmpty else {
            note("That message is not kept yet: try again in a moment.")
            return nil
        }
        if working { _ = await control("interrupt") }
        let (_, line) = await Host.run(host,
            "grep -h -m1 \(Host.quote("\"uuid\":\"\(row.uuid)\"")) ~/.claude/projects/*/\(Host.quote(sessionID + ".jsonl"))")
        guard let record = try? JSONDecoder().decode(JSON.self, from: Data(line.utf8)) else {
            note("Could not find that message in the conversation.")
            return nil
        }
        let parent = record["parentUuid"]?.string
        guard await Kilod.rewind(sessionID, at: parent ?? "", on: host) else {
            note("\(host) could not take the message back.")
            return nil
        }
        return Session(sessionID, before: parent == nil ? nil : row.uuid, named: named)
    }

    func interrupt() {
        guard working else { return }
        Task { _ = await control("interrupt") }
    }

    func setModel(_ model: String) { self.model = model }

    /// Moves the session to another folder, as /cd does. A folder Claude has not worked in comes back to be
    /// trusted first: the second call passes it as `trusted`.
    func move(to path: String, trusted: String? = nil) async -> (moved: Bool, untrusted: String?, error: String?) {
        var fields: [String: JSON] = ["path": .string(path)]
        if let trusted { fields["trust_accepted"] = .bool(true); fields["trusted_directory"] = .string(trusted) }
        let reply = await control("set_cwd", fields)
        if let error = reply.error { return (false, nil, error) }
        if reply.body["status"]?.string == "needs_trust" { return (false, reply.body["directory"]?.string ?? path, nil) }
        if let cwd = reply.body["cwd"]?.string { folder = Host.quote(cwd); Self.watch?(self, .moved) }
        return (true, nil, nil)
    }

    /// The conversation so far, read from the file Claude Code keeps for it on the host. Returns the ids of what
    /// was read, so a line that also comes live is not shown twice.
    @discardableResult
    private func load(_ id: String, replacing: Bool = false) async -> Set<String> {
        // kilod reads the conversation on the host; its pictures come after the words. A tab may have nothing kept
        // yet: the host made it, and no one has spoken.
        guard let answer = await Kilod.ask(host, ["messages": id]), let list = answer["messages"],
              let data = try? JSONSerialization.data(withJSONObject: list),
              var earlier = try? JSONDecoder().decode([RemoteMessage].self, from: data) else { return [] }
        var known = Set(answer["uuids"] as? [String] ?? [])
        // The id each message was sent with, by the id the transcript keeps it under: the live echo and the outbox
        // name it by the first.
        let sentAs = answer["sent"] as? [String: String] ?? [:]
        known.formUnion(sentAs.values)
        for uuid in known { arrived(uuid) }
        if let before, let cut = earlier.firstIndex(where: { $0.id == before }) { earlier = Array(earlier[..<cut]) }
        let (restored, pending) = restored(earlier, sentAs: sentAs)
        // A tab that kept its rows while it rested shows them until the new ones are in, then takes those.
        if replacing { rows = restored } else {
            let read = Set(restored.map(\.id))
            rows = restored + rows.filter { !read.contains($0.id) }
        }
        if !pending.isEmpty { Task { await fetch(pending, of: id) } }
        return known
    }

    /// The rows of kilod's messages, in their order, and the pictures still to fetch: the row each goes in, and its id.
    private func restored(_ earlier: [RemoteMessage], sentAs: [String: String]) -> (rows: [Row], pictures: [(row: Int, id: String)]) {
        var restored: [Row] = []
        // Pictures still to fetch from kilod: the row they go in, and their own id.
        var pending: [(row: Int, id: String)] = []
        var used: Set<Int> = []
        for message in earlier {
            let kind: Row.Kind = switch message.role {
            case .user: .you
            case .assistant: .claude
            case .tool: .tool
            case .note: .note
            }
            // A message's blocks come as rows of their own ("uuid.index"): its pictures and its words make one row.
            let uuid = String(message.id.split(separator: ".").first ?? "")
            if kind == .you, let last = restored.indices.last, restored[last].kind == .you, restored[last].uuid == uuid {
                if message.image == true {
                    pending.append((restored[last].id, message.id))
                } else {
                    let (files, words) = AttachedFiles.split(message.text)
                    if restored[last].quote == nil { restored[last].quote = message.quote }
                    restored[last].files += files
                    restored[last].text += (restored[last].text.isEmpty ? "" : "\n") + words
                }
                continue
            }
            // The person's message is one row, named by the id it was sent with, as its live echo is.
            var id = number(kind == .you ? sentAs[uuid] ?? uuid : message.id)
            // A record the transcript holds twice is two rows.
            if !used.insert(id).inserted { next += 1; id = next }
            var row = Row(id: id, kind: kind, text: message.text)
            if kind == .note { row.text = message.text == "interrupted" ? "Interrupted." : "Conversation compacted." }
            if kind == .tool { row.tool = message.text; row.text = ""; row.state = .done }
            if kind == .you {
                row.uuid = uuid
                row.quote = message.quote
                if message.image == true {
                    row.text = ""
                    pending.append((row.id, message.id))
                } else {
                    (row.files, row.text) = AttachedFiles.split(message.text)
                }
            }
            restored.append(row)
        }
        return (restored, pending)
    }

    /// The pictures of kilod's tab, one at a time after its words are shown.
    private func fetch(_ pending: [(row: Int, id: String)], of id: String) async {
        for one in pending {
            guard let answer = await Kilod.ask(host, ["image": id, "row": one.id]),
                  let data = (answer["data"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let picture = Thumbnail.of(data), let i = rows.firstIndex(where: { $0.id == one.row }) else { continue }
            rows[i].pictures.append(picture)
            rows[i].originals.append(data)
        }
    }

    func answer(allow: Bool) {
        guard let ask else { return }
        write(StreamInput.answer(request: ask.id, allow: allow, input: ask.input))
        self.ask = nil
    }

    /// Answers AskUserQuestion's form: one answer per question, put in its input as kilod does for the phone.
    func answer(_ answers: [String]) {
        guard let ask, let form = ask.form, case .object(var input) = ask.input else { return }
        input["answers"] = .object(form.answered(answers).mapValues { .string($0) })
        write(StreamInput.answer(request: ask.id, allow: true, input: .object(input)))
        self.ask = nil
    }

    private func askPanel() {
        // Not of a session that sleeps: asking would start it.
        guard greeted, !panelAsked else { return }
        panelAsked = true
        write(StreamInput.render(id: "panel", client: Self.client, component: "AbovePrompt", columns: columns, rows: 40))
    }

    /// Every line both ways, to the file named by `ZYX_DESK_LOG`, for debugging the protocol.
    private static let logFile: FileHandle? = ProcessInfo.processInfo.environment["ZYX_DESK_LOG"].flatMap {
        FileManager.default.createFile(atPath: $0, contents: nil)
        return FileHandle(forWritingAtPath: $0)
    }

    private func log(_ way: String, _ line: String) {
        guard let file = Self.logFile else { return }
        file.write(Data("\(Date().timeIntervalSince1970) \(way) \(line)\n".utf8))
    }

    private func write(_ line: String) {
        log(">", line)
        let data = Data((line + "\n").utf8)
        if let link { try? link.write(contentsOf: data) } else { unsent.append(data) }
    }

    private func receive(_ data: Data) {
        if data.isEmpty { return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...end)
            log("<", line)
            if loading, Self.said(line) != nil { held.append(line); continue }
            for event in StreamEvent.parse(line) { apply(event) }
        }
    }

    /// For a line of the conversation itself (a message, or a piece of one): its kind and its id.
    private static func said(_ line: String) -> (type: String, uuid: String?)? {
        guard let json = try? JSONDecoder().decode(JSON.self, from: Data(line.utf8)), let type = json["type"]?.string,
              ["user", "assistant", "stream_event"].contains(type) else { return nil }
        return (type, json["uuid"]?.string)
    }

    /// The kept conversation is in: the lines that waited are taken, without what it already holds, then what the
    /// person sent meanwhile goes out.
    private func settle(_ known: Set<String>) {
        guard loading else { return }
        loading = false
        let lines = held
        held = []
        for line in lines {
            guard let said = Self.said(line) else { continue }
            // Pieces of a reply are only good from its start: the whole reply follows as a line of its own.
            if said.type == "stream_event" { continue }
            if let uuid = said.uuid, known.contains(uuid) { continue }
            for event in StreamEvent.parse(line) { apply(event) }
        }
        flush()
    }

    private func apply(_ event: StreamEvent) {
        switch event {
        case .ready(let session, let model):
            self.model = model
            // A turn began, here or on the phone: Claude Code runs.
            asleep = false; greet()
            if !session.isEmpty, session != sessionID { sessionID = session; Self.watch?(self, .moved) }
        case .commands(let names):
            // Names first; the answer to `initialize` brings what each does.
            if !described { commands = DeskCommand.catalog(names.map { SlashCommand(name: $0) }) }
        case .reply(let id, let body, let error):
            if id == "init", error == nil {
                let claude = SlashCommand.list(from: body)
                commands = DeskCommand.catalog(claude)
                described = true
                // Skills a person may type by their short name, which the list above leaves out.
                Task {
                    let reply = await control("get_skills_dialog")
                    commands = DeskCommand.catalog(claude, skills: SlashCommand.skills(from: reply.body))
                }
            } else if let done = waiting.removeValue(forKey: id) {
                done.resume(returning: (body, error))
            }
        case .tasks(let list):
            tasks = list
        case .compacted(let uuid):
            // The same words as the mark a transcript read again shows.
            if uuid.isEmpty || !rows.contains(where: { $0.uuid == uuid }) { add(.note, "Conversation compacted.") { $0.uuid = uuid } }
        case .echo(let uuid, let said, let pictures):
            // The message it answers is a line above the bubble, not words (`Quote`).
            let (quote, text) = Quote.split(said)
            // Where the person stopped a turn: a mark, not their words.
            if Transcript.interrupted(text) {
                if !rows.contains(where: { $0.uuid == uuid }) { add(.note, "Interrupted.") { $0.uuid = uuid } }
                break
            }
            if let row = arrived(uuid) {
                // Sent from here: it takes its place in the conversation, the same bubble.
                if !rows.contains(where: { $0.uuid == uuid }) { close(); rows.append(row) }
            }
            else if let id = typed.removeValue(forKey: uuid), let i = rows.firstIndex(where: { $0.id == id }) { rows[i].uuid = uuid }
            else if let i = rows.lastIndex(where: { $0.kind == .you && $0.uuid.isEmpty && $0.text == text }) { rows[i].uuid = uuid }
            else if !rows.contains(where: { $0.uuid == uuid }) {
                // Said on the phone, or in another window: it shows here as it was said there.
                close()
                let (files, words) = AttachedFiles.split(text)
                let shown = pictures.compactMap { data in Thumbnail.of(data).map { (data, $0) } }
                numbers[uuid] = next + 1
                add(.you, words) {
                    $0.uuid = uuid; $0.files = files; $0.pictures = shown.map(\.1); $0.originals = shown.map(\.0); $0.quote = quote
                }
                suggestion = ""
                working = true
            }
        case .attached(let session, let running, let working):
            // A session the host just made has nothing said in it yet.
            let made = sessionID.isEmpty
            if !session.isEmpty, session != sessionID { sessionID = session; Self.watch?(self, .moved) }
            self.working = working
            asleep = !running
            if running { greet() }
            // The way back after it was lost: the rows are read again, with what was said meanwhile.
            if let lost {
                self.lost = nil
                rows.removeAll { $0.id != lost }
                typed = [:]
                renote(lost, "Connected to \(host) again.")
            }
            if !made {
                loading = true
                held = []
                loads += 1
                let turn = loads
                let replacing = refresh
                refresh = false
                Task { settle(await load(sessionID, replacing: replacing)) }
                // A host that does not answer must not hold the tab for ever.
                Task { try? await Task.sleep(for: .seconds(20)); if loads == turn { settle([]) } }
            }
        case .unsent(let uuid, let typed):
            fail(uuid, spent: typed)
        case .detached(let reason):
            // `offline` is the host between two runs: the connection is made again when this one closes.
            guard reason != "offline" else { break }
            ended = true
            working = false
            ask = nil
            note(reason == "closed" ? "This tab was closed." : "\(host) no longer keeps this session.")
        case .cancel(let request):
            if ask?.id == request { ask = nil }
        case .text(let text):
            finish(.claude, Transcript.unmarked(text))
        case .thinking(let text):
            finish(.thinking, text)
        case .textDelta(let piece):
            grow(.claude, piece)
        case .thinkingDelta(let piece):
            grow(.thinking, piece)
        case .tool(let id, let name, let summary, let input):
            close()
            add(.tool, summary) { $0.tool = name; $0.toolID = id; $0.input = input }
        case .toolResult(let id, let text, let failed):
            if let i = rows.lastIndex(where: { $0.toolID == id }) {
                rows[i].output = text
                rows[i].state = failed ? .failed : .done
            }
        case .ask(let request, let tool, let summary, let input):
            ask = Ask(id: request, tool: tool, summary: summary, input: input)
            Self.watch?(self, .ask)
        case .invalidate:
            askPanel()
        case .panel(_, let tree):
            panel = tree
            panelAsked = false
        case .done:
            close()
            working = false
            Self.watch?(self, .done)
        case .suggestion(let text):
            suggestion = text
        }
    }

    /// A piece of the block being written: onto the live row of its kind, or a new one.
    private func grow(_ kind: Row.Kind, _ piece: String) {
        if let i = rows.indices.last, rows[i].live, rows[i].kind == kind {
            if kind == .claude { live.text += piece } else { rows[i].text += piece }
        } else {
            close()
            if kind == .claude { live.text = piece }
            add(kind, piece) { $0.live = true }
        }
    }

    /// A row's words now: the live reply's come from `live`.
    func words(_ row: Row) -> String {
        row.live && row.kind == .claude && rows.last?.id == row.id ? live.text : row.text
    }

    /// The whole block: it replaces the live row it was written into, or comes as a row of its own.
    private func finish(_ kind: Row.Kind, _ text: String) {
        if let i = rows.indices.last, rows[i].live, rows[i].kind == kind {
            rows[i].text = text
            rows[i].live = false
            rows[i].took = Date.now.timeIntervalSince(rows[i].began)
        } else {
            close()
            add(kind, text)
        }
    }

    private func close() {
        if let i = rows.indices.last, rows[i].live {
            if rows[i].kind == .claude { rows[i].text = live.text }
            rows[i].live = false
            rows[i].took = Date.now.timeIntervalSince(rows[i].began)
        }
    }

    private func add(_ kind: Row.Kind, _ text: String, _ fill: (inout Row) -> Void = { _ in }) {
        next += 1
        var row = Row(id: next, kind: kind, text: text)
        fill(&row)
        rows.append(row)
    }

    /// The number of the row that shows `message` (kilod's id for it): the same each time the conversation is read
    /// again. Every row's number comes from the one count, so no two rows ever share one: rows read back were once
    /// numbered apart (-1000, -1001, …) and met the steps' numbers after a thousand live rows, and an old message
    /// was drawn in the place of a new turn's steps (#302).
    private func number(_ message: String) -> Int {
        if let known = numbers[message] { return known }
        next += 1
        numbers[message] = next
        return next
    }
}

// MARK: Sample

extension Session {
    /// Reads the form kilod holds for this tab, once the list says it waits on the person with no question on the
    /// stream: a form for secrets.
    func lookForSecret() {
        guard !looking, ask == nil else { return }
        looking = true
        Task { [weak self, host, sessionID] in
            let pane = await Kilod.ask(host, ["screen": sessionID])
                .flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                .flatMap { try? JSONDecoder().decode(RemotePane.self, from: $0) }
            guard let self else { return }
            looking = false
            secret = Self.secretForm(pane)
        }
    }

    /// The form for secrets on a screen kilod drew, or nil for any other.
    static func secretForm(_ pane: RemotePane?) -> SecretForm? {
        guard let pane, pane.waiting, let form = pane.form, form.fields != nil else { return nil }
        return SecretForm(form: form, seen: pane.mark)
    }

    /// Sends the secrets typed to kilod, which keeps them in its store: the form goes at once.
    func fill(_ values: [String]) {
        guard let secret else { return }
        self.secret = nil
        Task { [host, sessionID] in _ = await Kilod.ask(host, ["answer": sessionID, "seen": secret.seen, "answers": values]) }
    }

    /// Declines the form for secrets.
    func declineSecret() {
        guard let secret else { return }
        self.secret = nil
        Task { [host, sessionID] in _ = await Kilod.ask(host, ["press": sessionID, "key": "escape", "seen": secret.seen]) }
    }

    /// Made-up tabs for a screenshot (`ZYX_DESK_SAMPLE=1`): home with a few words each way, and a work tab mid-turn
    /// with thinking, tools done and one running. They follow nothing: no connection is made.
    /// A made-up screenshot for the sample's sent picture.
    static let samplePicture = NSImage(size: NSSize(width: 160, height: 120), flipped: false) { rect in
        NSGradient(starting: .systemOrange, ending: .systemPink)?.draw(in: rect, angle: 45)
        return true
    }

    /// And a phone's screenshot, tall: the photo bubble's height cap shows on it.
    static let sampleShot = NSImage(size: NSSize(width: 390, height: 845), flipped: false) { rect in
        NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: rect, angle: -60)
        return true
    }

    static func samples() -> [Session] {
        let home = Session("00000000-0000-4000-8000-000000000001", named: "Kilo")
        home.home = true
        home.started = true
        home.rows = [
            Row(id: 0, kind: .you, text: "今天下午有什麼要注意的？"),
            Row(id: 1, kind: .claude, text: "3 點有組會，簡報已經放在 slide.zyx.tw/xrp。\n\n包裹到了 7-11，交大門市，取件到 12-10。"),
            Row(id: 2, kind: .you, text: "好，謝謝"),
            Row(id: 3, kind: .you, text: "[image 1][image 2] 晚點幫我看一下 CI", pictures: [Self.samplePicture, Self.sampleShot]),
            Row(id: 4, kind: .claude, text: "```kilo\n{\"type\": \"react\", \"emoji\": \"🫡\"}\n```"),
            Row(id: 5, kind: .claude, text: "@Loki 組會前 10 分鐘我再提醒你。"),
            Row(id: 6, kind: .claude, text: "CI 綠了會直接合併。合併後我會把 Mac 和 iPhone 都裝好，再把對照圖放到 dev.zyx.tw，你回來看一眼就好，不用再自己操作任何步驟。"),
            Row(id: 7, kind: .claude, text: """
                今天的進度：
                ```kilo
                {"type": "stats", "items": [{"label": "PR", "value": "3"}, {"label": "CI", "value": "綠"}]}
                ```
                ```kilo
                {"type": "card", "title": "側欄改版", "subtitle": "已合併", "icon": "sidebar.left"}
                ```
                ```kilo
                {"type": "link", "url": "https://dev.zyx.tw/kilo-sidebar-layer-1210", "title": "對照圖"}
                ```
                """),
        ]
        // `ZYX_DESK_SAMPLE=paragraphs`: home holds only messages of several paragraphs and blocks (`ParagraphSample`).
        if ProcessInfo.processInfo.environment["ZYX_DESK_SAMPLE"] == "paragraphs" {
            home.rows = [
                Row(id: 0, kind: .claude, text: ParagraphSample.blocks),
                Row(id: 1, kind: .you, text: ParagraphSample.person),
                Row(id: 2, kind: .claude, text: ParagraphSample.paragraphs),
            ]
        }
        let work = Session("00000000-0000-4000-8000-000000000002", named: "zyx app 的側欄")
        work.started = true
        work.working = true
        if ProcessInfo.processInfo.environment["ZYX_DESK_FORM"] == "question" {
            // The owner's own question of 12-10, the one the form looked plain on.
            let json = #"{"questions": [{"question": "XRP 簡報的硬體和系統圖示要用哪一套？", "header": "圖示", "multiSelect": false, "options": [{"label": "Tabler (Recommended)", "description": "線條粗細一致，硬體圖示最齊"}, {"label": "Lucide", "description": "比較細、比較圓"}, {"label": "Phosphor", "description": "有多種粗細可選"}, {"label": "Bootstrap", "description": "比較方正、偏介面風格"}]}]}"#
            let input = (try? JSONDecoder().decode(JSON.self, from: Data(json.utf8))) ?? .null
            for tab in [home, work] { tab.ask = Ask(id: "sample", tool: "AskUserQuestion", summary: "", input: input) }
        }
        if ProcessInfo.processInfo.environment["ZYX_DESK_FORM"] == "secret" {
            // On both tabs: the sample opens on the work tab.
            for tab in [home, work] {
                tab.secret = SecretForm(form: RemoteForm(secret: "實驗室 wiki 的帳密", fields: ["帳號", "密碼"]), seen: "")
            }
        }
        let ago = Date.now.addingTimeInterval(-40)
        work.rows = [
            Row(id: 0, kind: .you, text: "側欄的按鈕點左緣沒反應，幫我查一下"),
            Row(id: 1, kind: .thinking, text: "The edge strip overlays the button.", began: ago, took: 4),
            Row(id: 2, kind: .tool, text: "ZyxApp/ZyxApp.swift", tool: "Read", output: "…", state: .done),
            Row(id: 3, kind: .tool, text: "safeAreaBar", tool: "Grep", output: "ZyxApp/ZyxApp.swift:58", state: .done),
            Row(id: 4, kind: .claude, text: "找到了：左緣 20 pt 的拖曳條蓋在按鈕上，點擊被它吃掉。\n\n我把拖曳改成跟頁面滑動共用同一個手勢。"),
            Row(id: 9, kind: .tool, text: "跑一次舊的 UI 測試", tool: "Bash", input: "xcodebuild test", output: "** TEST FAILED **", state: .failed),
            Row(id: 10, kind: .claude, text: "舊的測試失敗了，我改用新的再跑一次。"),
            Row(id: 5, kind: .you, text: "好，順便跑一次 UI 測試"),
            Row(id: 6, kind: .tool, text: "跑側欄的 UI 測試", tool: "Bash",
                input: "xcodebuild test -only-testing:ZyxUITests/SidebarTests", output: "** TEST SUCCEEDED **", state: .done),
            Row(id: 7, kind: .tool, text: "把測試結果、截圖與量測數字整理後複製到共用資料夾，給明天的報告使用", tool: "Bash",
                input: "cd ~ && cp /var/lib/zyx/report.json ~/shared/", output: "", state: .done),
            Row(id: 8, kind: .thinking, text: "", live: true, began: Date.now),
        ]
        return [home, work]
    }

    /// The made-up task list beside `samples()`: one waiting, one owned by the work tab, two queued, one done today.
    static func sampleBoard(_ tabs: [Session]) -> RemoteBoard {
        func issue(_ n: Int) -> String { "https://github.com/zyx-tw/app/issues/\(n)" }
        // `ZYX_DESK_NOTHING_WAITS=1` leaves out what waits on the person: the button without a number.
        let quiet = ProcessInfo.processInfo.environment["ZYX_DESK_NOTHING_WAITS"] != nil
        return RemoteBoard(at: 1, tasks: [
            RemoteBoardTask(key: "zyx-tw/app#249", title: "Mac: paste a picture into the form", url: issue(249), state: "waiting"),
            RemoteBoardTask(key: "zyx-tw/app#271", title: "Mac: task list in Kilo.app's right column", url: issue(271),
                            state: "owned", tab: tabs.last?.sessionID),
            RemoteBoardTask(key: "zyx-tw/trip#64", title: "Trip: exits for Shinjuku station", url: issue(64), state: "queued"),
            RemoteBoardTask(key: "zyx-tw/golem#83", title: "golem: deploy history page", url: issue(83), state: "blocked"),
        ].filter { !quiet || $0.group != .waiting }, done: [
            RemoteBoardDone(key: "zyx-tw/app#270", title: "iOS: task list drawer from the right", url: issue(270), closed: 0),
        ])
    }

    /// The made-up tabs of a performance check (`ZYX_DESK_SAMPLE=perf`): home as long as a real day's, `ZYX_DESK_ROWS`
    /// rows (600 by default), and five tabs beside it, `ZYX_DESK_WORKING` of them (5) at work.
    static func perfSamples() -> [Session] {
        let count = Int(ProcessInfo.processInfo.environment["ZYX_DESK_ROWS"] ?? "") ?? 600
        let base = samples()
        let home = base[0]
        home.rows = (0..<count).map { i in
            let one = (base[0].rows + base[1].rows)[i % (base[0].rows.count + base[1].rows.count)]
            var row = Row(id: i, kind: one.kind, text: one.text, tool: one.tool, output: one.output, state: .done)
            row.pictures = one.pictures
            return row
        }
        home.next = count
        let working = Int(ProcessInfo.processInfo.environment["ZYX_DESK_WORKING"] ?? "") ?? 5
        let work = (1...5).map { i in
            let tab = Session("00000000-0000-4000-8000-00000000010\(i)", named: "工作分頁 \(i)")
            tab.started = true
            tab.working = i <= working
            tab.rows = base[1].rows
            return tab
        }
        return [home] + work
    }

    /// What kilod said, as a line of the stream, for a check with no connection.
    func hear(_ line: String) { StreamEvent.parse(line).forEach(apply) }

    /// The conversation as kilod keeps it, for a check with no connection.
    func restore(_ messages: [RemoteMessage]) { rows = restored(messages, sentAs: [:]).rows }

    /// A row as the stream would add it, for a check of how the conversation scrolls.
    func append(_ kind: Row.Kind, _ text: String, working: Bool? = nil) {
        add(kind, text)
        if let working { self.working = working }
    }

    /// A performance check's reply as Claude writes it: a piece onto the live reply, which ends after 1,200 letters
    /// and the next piece starts another.
    func perfGrow(_ piece: String) {
        grow(.claude, piece)
        if live.text.count > 1200 { finish(.claude, live.text) }
    }
}
