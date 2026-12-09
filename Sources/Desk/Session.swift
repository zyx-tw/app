import AppKit
import Observation
import ZyxKit

/// One Claude Code session in `stream-json` mode, on the host named by `ZYX_DESK_HOST`
/// (an ssh alias, `sandbox` by default; `local` runs it on this Mac).
@MainActor @Observable
final class Session: Identifiable {
    let id = UUID()
    struct Row: Identifiable {
        /// A note is Desk's own line in the conversation: what a command did, or why it does nothing here.
        enum Kind { case you, claude, thinking, tool, note }
        let id: Int
        let kind: Kind
        /// The message, the thinking, or for a tool the one input that says what it does.
        var text: String
        var tool = ""
        var toolID = ""
        var output = ""
        var state = ToolState.running
        /// Still being written: the reply or the thinking grows as its pieces arrive.
        var live = false
        /// When the row began, and for thinking how long it took.
        var began = Date.now
        var took: TimeInterval?
        /// For the person's message, the id Claude Code recorded it under: where /rewind goes back to.
        var uuid = ""
        /// For the person's message, the pictures as they are shown (`Thumbnail`), the bytes they were sent as, and
        /// the names of the files sent with it.
        var pictures: [NSImage] = []
        var originals: [Data] = []
        var files: [String] = []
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
    private(set) var panel: InkNode?
    private(set) var working = false
    private(set) var model = ""
    /// The slash commands the composer offers: Claude Code's, with what each does, and Desk's own.
    private(set) var commands: [SlashCommand] = DeskCommand.catalog([])
    /// Claude Code's id for this conversation, from its first message.
    private(set) var sessionID = ""
    /// The permission mode: default, plan, acceptEdits, auto or bypassPermissions.
    private(set) var mode = "default"
    /// The mode the session is in when it is not planning: a host that keeps sessions runs them without asking.
    var usual: String { follows ? "bypassPermissions" : "default" }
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
    /// What the person sent, oldest first, for Up and for Escape twice.
    var sent: [String] { rows.filter { $0.kind == .you }.map(\.text) }
    private(set) var ended = false
    /// What the person will likely type next: Claude's guess after a turn, or one of Claude Code's examples at the start.
    private(set) var suggestion = ["fix typecheck errors", "how does this project work?", "write a test for the last change",
                                   "how do I log an error?"].randomElement()!

    let host: String
    /// Whether kilod keeps this session in one of its tabs and Desk only follows it, beside the phone.
    let follows: Bool
    /// For a followed session: its name in the host's list, shown until its rows are read, and whether its
    /// Claude Code runs there now. One that does not starts when the person first says or asks something.
    /// The name the host lists the conversation under, which a rename there changes.
    var named: String?
    /// Whether this is the home conversation: its tab stays first, cannot be closed and is named `DeskHost.homeTab`.
    var home = false
    private(set) var asleep: Bool
    /// Whether the session was started here: a followed one may wait until its tab is first shown.
    private(set) var started = false
    /// Whether Claude Code was asked what it offers. A followed session that sleeps is not, so it stays asleep.
    private var greeted = false
    /// A followed session reads the conversation the host kept before it takes what comes live: the lines that
    /// come meanwhile wait here, and so does what the person sends.
    private var loading = false
    private var loads = 0
    private var held: [String] = []
    private var queued: [@MainActor () -> Void] = []
    private(set) var folder: String
    /// The conversation to continue, whether to continue it as a copy, and where in it to stop.
    let resume: String?
    let fork: Bool
    let at: String?
    /// For a rewound conversation, the message it goes back to before: the earlier rows stop there.
    let before: String?
    /// More folders Claude may work in.
    let dirs: [String]
    /// The tab's name: the host's name for the conversation, else its first message, or "New Session" until there is
    /// one.
    var title: String {
        if home, let name = DeskHost.homeTab { return name }
        if follows, let named, !named.isEmpty { return named }
        guard let first = rows.first(where: { $0.kind == .you }) else { return named ?? "New Session" }
        let text = first.text.isEmpty ? first.files.first ?? "Image" : first.text
        return text.split(separator: "\n").first.map(String.init) ?? text
    }
    /// Where the session runs, as the tab's tooltip shows it.
    var place: String { "\(host):\(folder)" }
    private var process = Process()
    private var input = Pipe()
    /// A followed session's connection to kilod, through the host's one tunnel (`Tunnel`).
    private var link: FileHandle?
    /// Each connection made counts up: the end of an older one says nothing about the one now.
    private var linked = 0
    /// Lines written while the connection is still being made: they go once it is there.
    private var unsent: [Data] = []
    private var buffer = Data()
    /// For a followed session: the person closed the tab, and the line that says the connection is being made again.
    private var stopped = false
    private var lost: Int?
    private var next = 0
    private var panelAsked = false
    private var described = false
    private var waiting: [String: CheckedContinuation<(body: JSON, error: String?), Never>] = [:]
    private static let client = "zyx-desk"
    /// The panel's width in cells, from the window: mods fit their panels to it.
    private(set) var columns = 120

    /// Whether Claude Code is running and takes messages and control requests.
    var running: Bool { follows ? link != nil : process.isRunning }

    init(host: String? = nil, folder: String? = nil, resume: String? = nil, fork: Bool = false,
         at: String? = nil, before: String? = nil, dirs: [String] = [], named: String? = nil, asleep: Bool = false) {
        self.named = named
        self.asleep = asleep
        let env = ProcessInfo.processInfo.environment
        self.host = host ?? DeskHost.followed ?? env["ZYX_DESK_HOST"] ?? "sandbox"
        follows = DeskHost.followed != nil && self.host == DeskHost.followed
        if follows { mode = "bypassPermissions" }
        self.folder = folder ?? env["ZYX_DESK_DIR"] ?? "~"
        // A continued conversation keeps its id; a copy gets a new one with its first message.
        sessionID = fork ? "" : resume ?? ""
        self.resume = resume
        self.fork = fork
        self.at = at
        self.before = before
        self.dirs = dirs
    }

    /// The same conversation in a new process: for /restart, /fork, /add-dir and /rewind.
    func again(fork: Bool = false, at: String? = nil, dirs: [String]? = nil) -> Session {
        Session(host: host, folder: folder, resume: sessionID.isEmpty ? resume : sessionID, fork: fork, at: at,
                dirs: dirs ?? self.dirs)
    }

    /// Starts the session if its tab is shown for the first time, or follows it again after it rested.
    func wake() {
        shownAt = Date()
        guard !started else { return }
        if resting {
            resting = false
            // Its kept rows stay on screen while the new ones are read.
            refresh = !rows.isEmpty
            process = Process()
            input = Pipe()
            buffer = Data()
            greeted = false
            panelAsked = false
        }
        start()
    }

    /// A followed tab off screen with nothing under way lets go of its connection and its rows after a while: they
    /// hold most of the app's memory. `wake` follows it again and reads the rows back from the host.
    private(set) var resting = false
    /// Since when the tab has had nothing under way, while it is off screen.
    @ObservationIgnored var quietSince: Date?
    /// Nothing under way: no turn, no question, no work in the background, no rows still being read.
    var quiet: Bool { follows && started && !resting && !working && ask == nil && tasks.isEmpty && !loading }

    /// When the tab was last shown: the tabs shown last keep their rows while they rest.
    @ObservationIgnored var shownAt = Date.distantPast
    /// Rested with its rows kept: they are read again, and replaced at once, when it wakes.
    @ObservationIgnored private var refresh = false
    /// The rows are still on their way, and there are none to show meanwhile.
    var reading: Bool { rows.isEmpty && started && !ended && (loading || follows && link == nil) }

    /// Lets go of the connection; `keep` false lets go of the rows too, also of a tab already resting.
    func rest(keep: Bool) {
        if resting {
            if !keep, !rows.isEmpty { rows = []; echoes = [:] }
            return
        }
        guard quiet else { return }
        resting = true
        started = false
        quietSince = nil
        unlink()
        panel = nil
        if !keep { rows = []; echoes = [:] }
    }

    func start() {
        started = true
        // `ZYX_DESK_FLAGS` adds flags, such as `--plugin-dir` to try a mod before it ships.
        let extra = ProcessInfo.processInfo.environment["ZYX_DESK_FLAGS"].map { " " + $0 } ?? ""
        var flags = ""
        if let resume { flags += " --resume " + Host.quote(resume) + (fork ? " --fork-session" : "") }
        if let at { flags += " --resume-session-at " + Host.quote(at) }
        for dir in dirs { flags += " --add-dir " + Host.quote(dir) }
        let claude = "claude -p --input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio --thinking-display summarized --prompt-suggestions true --include-partial-messages --replay-user-messages" + flags + extra
        if follows {
            // kilod keeps the session's Claude Code: this only follows the tab, through its socket.
            guard !sessionID.isEmpty else { ended = true; return }
            follow()
            return
        } else if host == "local" {
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", "cd \(folder) && CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 exec \(claude)"]
        } else {
            // The env file holds what the mods need (their tokens) and turns mods on. Claude may read the files
            // Desk copies over without asking.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-T", host,
                                 "set -a; [ -f ~/.config/zyx/claude.env ] && . ~/.config/zyx/claude.env; set +a; mkdir -p ~/.cache/desk/uploads; cd \(folder) && exec \(claude) --add-dir ~/.cache/desk/uploads"]
        }
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let reading = output.fileHandleForReading
        reading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // The end of the output: nothing more to wait for on this pipe.
            if data.isEmpty { handle.readabilityHandler = nil }
            Task { @MainActor in self?.receive(data) }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.gone() }
        }
        do { try process.run() } catch { ended = true; return }
        if let resume { Task { await load(resume) } }
        greet()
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
                let data = handle.availableData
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

    /// The session's Claude Code ended, or the way to a followed one was lost.
    private func gone() {
        working = false
        for (_, done) in waiting { done.resume(returning: (.null, "The session has ended.")) }
        waiting = [:]
        // Let go on purpose: `wake` follows it again.
        if resting { return }
        // A followed session goes on at the host: only the way to it was lost.
        if follows, !stopped, !ended { reconnect(after: 3) } else { ended = true }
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
        if process.isRunning { process.terminate() }
    }

    /// Follows the session again once the way to its host is back: the host restarted, or the network dropped.
    /// What was said meanwhile is read from the conversation the host kept.
    private func reconnect(after seconds: Double) {
        if lost == nil { lost = note("Lost the connection to \(host). Trying again…") }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !stopped, !ended else { return }
            process = Process()
            input = Pipe()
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
        if loading { queued.append { [weak self] in self?.send(text) }; return }
        if follows { greet() }
        add(.you, text)
        let uuid = UUID().uuidString.lowercased()
        if let i = rows.indices.last { echoes[uuid] = rows[i].id }
        suggestion = ""
        working = true
        write(StreamInput.message(text, uuid: uuid))
    }

    /// Sends the words with what is attached: pictures in the message, other files copied to the machine first and
    /// named in it by their path there.
    func send(_ text: String, with attachments: [Attachment]) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ended, !text.isEmpty || !attachments.isEmpty else { return }
        guard !attachments.isEmpty else { send(text); return }
        if loading { queued.append { [weak self] in Task { await self?.send(text, with: attachments) } }; return }
        if follows { greet() }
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
        let words = AttachedFiles.message(text, paths: paths)
        add(.you, text) { $0.pictures = pictures; $0.originals = originals; $0.files = names }
        // Replayed, the message comes back with other words (paths, Claude Code's own marks for the pictures): the
        // row matches it by the id it was sent with.
        let uuid = UUID().uuidString.lowercased()
        if let i = rows.indices.last { rows[i].text = text; echoes[uuid] = rows[i].id }
        suggestion = ""
        write(StreamInput.message(words, images: images, uuid: uuid))
    }

    /// Messages sent from here, by the id they were sent with: the row their echo belongs to.
    private var echoes: [String: Int] = [:]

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
        if follows { greet() }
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
    /// (`--resume-session-at`); a followed session's host does that for every client. Nil, with a note, when the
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
        if follows {
            guard await Kilod.rewind(sessionID, at: parent ?? "", on: host) else {
                note("\(host) could not take the message back.")
                return nil
            }
            return Session(host: host, resume: sessionID, before: parent == nil ? nil : row.uuid, named: named)
        }
        // The first message has nothing before it: going back before it is a new conversation.
        guard let parent else { return Session(host: host, folder: folder, dirs: dirs) }
        return Session(host: host, folder: folder, resume: sessionID, at: parent, before: row.uuid, dirs: dirs)
    }

    func interrupt() {
        guard working else { return }
        Task { _ = await control("interrupt") }
    }

    func setModel(_ model: String) { self.model = model }

    func setMode(_ mode: String) async -> String? {
        let reply = await control("set_permission_mode", ["mode": .string(mode)])
        if reply.error == nil { self.mode = reply.body["mode"]?.string ?? mode }
        return reply.error
    }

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
        var earlier: [RemoteMessage]
        let known: Set<String>
        // The file itself, when it was read here; kilod's tabs are read on the host and their pictures come after.
        var jsonl: Data?
        if follows {
            // A followed session may have nothing kept yet: the host made it, and no one has spoken.
            guard let answer = await Kilod.ask(host, ["messages": id]), let list = answer["messages"],
                  let data = try? JSONSerialization.data(withJSONObject: list),
                  let messages = try? JSONDecoder().decode([RemoteMessage].self, from: data) else { return [] }
            earlier = messages
            known = Set(answer["uuids"] as? [String] ?? [])
        } else {
            let (ok, output) = await Host.run(host, "tail -c 4000000 ~/.claude/projects/*/\(Host.quote(id + ".jsonl")) 2>/dev/null")
            guard ok else { note("Could not read the earlier conversation."); return [] }
            jsonl = Data(output.utf8)
            earlier = Transcript.messages(jsonl: jsonl!, limit: 400)
            known = Set(output.matches(of: /"uuid":"([0-9a-f-]{36})"/).map { String($0.1) })
        }
        if let before, let cut = earlier.firstIndex(where: { $0.id == before }) { earlier = Array(earlier[..<cut]) }
        var restored: [Row] = []
        // Pictures still to fetch from kilod: the row they go in, and their own id.
        var pending: [(row: Int, id: String)] = []
        for (i, message) in earlier.enumerated() {
            let kind: Row.Kind = switch message.role {
            case .user: .you
            case .assistant: .claude
            case .tool: .tool
            case .note: .note
            }
            // A message's blocks come as rows of their own ("uuid.index"): its pictures and its words make one row.
            let uuid = String(message.id.split(separator: ".").first ?? "")
            if kind == .you, let last = restored.indices.last, restored[last].kind == .you, restored[last].uuid == uuid {
                if message.image == true, jsonl == nil {
                    pending.append((restored[last].id, message.id))
                } else if message.image == true, let jsonl, let found = Transcript.image(jsonl: jsonl, row: message.id),
                   let picture = Thumbnail.of(found.data) {
                    restored[last].pictures.append(picture)
                    restored[last].originals.append(found.data)
                } else if message.image != true {
                    let (files, words) = AttachedFiles.split(message.text)
                    restored[last].files += files
                    restored[last].text += (restored[last].text.isEmpty ? "" : "\n") + words
                }
                continue
            }
            var row = Row(id: -1000 - i, kind: kind, text: message.text)
            if kind == .note { row.text = message.text == "interrupted" ? "Interrupted." : "Conversation compacted." }
            if kind == .tool { row.tool = message.text; row.text = ""; row.state = .done }
            if kind == .you {
                row.uuid = uuid
                if message.image == true {
                    row.text = ""
                    if jsonl == nil { pending.append((row.id, message.id)) }
                    if let jsonl, let found = Transcript.image(jsonl: jsonl, row: message.id), let picture = Thumbnail.of(found.data) {
                        row.pictures = [picture]
                        row.originals = [found.data]
                    }
                } else {
                    (row.files, row.text) = AttachedFiles.split(message.text)
                }
            }
            restored.append(row)
        }
        // A tab that kept its rows while it rested shows them until the new ones are in, then takes those.
        if replacing { rows = restored } else { rows.insert(contentsOf: restored, at: 0) }
        if !pending.isEmpty { Task { await fetch(pending, of: id) } }
        return known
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
        guard !follows || greeted, !panelAsked else { return }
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
        if follows {
            if let link { try? link.write(contentsOf: data) } else { unsent.append(data) }
        } else { try? input.fileHandleForWriting.write(contentsOf: data) }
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
        let sends = queued
        queued = []
        sends.forEach { $0() }
    }

    private func apply(_ event: StreamEvent) {
        switch event {
        case .ready(let session, let model):
            self.model = model
            // A turn began, here or on the phone: Claude Code runs.
            if follows { asleep = false; greet() }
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
        case .echo(let uuid, let text, let pictures):
            // Where the person stopped a turn: a mark, not their words.
            if Transcript.interrupted(text) {
                if follows, !rows.contains(where: { $0.uuid == uuid }) { add(.note, "Interrupted.") { $0.uuid = uuid } }
                break
            }
            if let id = echoes.removeValue(forKey: uuid), let i = rows.firstIndex(where: { $0.id == id }) { rows[i].uuid = uuid }
            else if let i = rows.lastIndex(where: { $0.kind == .you && $0.uuid.isEmpty && $0.text == text }) { rows[i].uuid = uuid }
            else if follows, !rows.contains(where: { $0.uuid == uuid }) {
                // Said on the phone, or in another window: it shows here as it was said there.
                close()
                let (files, words) = AttachedFiles.split(text)
                let shown = pictures.compactMap { data in Thumbnail.of(data).map { (data, $0) } }
                add(.you, words) { $0.uuid = uuid; $0.files = files; $0.pictures = shown.map(\.1); $0.originals = shown.map(\.0) }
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
                echoes = [:]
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
            finish(.claude, text)
        case .thinking(let text):
            finish(.thinking, text)
        case .textDelta(let piece):
            grow(.claude, piece)
        case .thinkingDelta(let piece):
            grow(.thinking, piece)
        case .tool(let id, let name, let summary):
            close()
            add(.tool, summary) { $0.tool = name; $0.toolID = id }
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
            rows[i].text += piece
        } else {
            close()
            add(kind, piece) { $0.live = true }
        }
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
}
