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
        /// For the person's message, the pictures and the names of the files sent with it.
        var pictures: [NSImage] = []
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
    /// The shells, monitors and subagents running beside the conversation.
    private(set) var tasks: [BackgroundTask] = []
    /// Pictures and files in the composer, waiting to be sent.
    var attached: [Attachment] = []
    /// What the person sent, oldest first, for Up and for Escape twice.
    var sent: [String] { rows.filter { $0.kind == .you }.map(\.text) }
    private(set) var ended = false
    /// What the person will likely type next: Claude's guess after a turn, or one of Claude Code's examples at the start.
    private(set) var suggestion = ["fix typecheck errors", "how does this project work?", "write a test for the last change",
                                   "how do I log an error?"].randomElement()!

    let host: String
    private(set) var folder: String
    /// The conversation to continue, whether to continue it as a copy, and where in it to stop.
    let resume: String?
    let fork: Bool
    let at: String?
    /// For a rewound conversation, the message it goes back to before: the earlier rows stop there.
    let before: String?
    /// More folders Claude may work in.
    let dirs: [String]
    /// The tab's name: the conversation's first message, or "New Session" until there is one.
    var title: String {
        guard let first = rows.first(where: { $0.kind == .you }) else { return "New Session" }
        let text = first.text.isEmpty ? first.files.first ?? "Image" : first.text
        return text.split(separator: "\n").first.map(String.init) ?? text
    }
    /// Where the session runs, as the tab's tooltip shows it.
    var place: String { "\(host):\(folder)" }
    private let process = Process()
    private let input = Pipe()
    private var buffer = Data()
    private var next = 0
    private var panelAsked = false
    private var described = false
    private var waiting: [String: CheckedContinuation<(body: JSON, error: String?), Never>] = [:]
    private static let client = "zyx-desk"
    /// The panel's width in cells, from the window: mods fit their panels to it.
    private(set) var columns = 120

    /// Whether Claude Code is running and takes messages and control requests.
    var running: Bool { process.isRunning }

    init(host: String? = nil, folder: String? = nil, resume: String? = nil, fork: Bool = false,
         at: String? = nil, before: String? = nil, dirs: [String] = []) {
        let env = ProcessInfo.processInfo.environment
        self.host = host ?? env["ZYX_DESK_HOST"] ?? "sandbox"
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

    func start() {
        // `ZYX_DESK_FLAGS` adds flags, such as `--plugin-dir` to try a mod before it ships.
        let extra = ProcessInfo.processInfo.environment["ZYX_DESK_FLAGS"].map { " " + $0 } ?? ""
        var flags = ""
        if let resume { flags += " --resume " + Host.quote(resume) + (fork ? " --fork-session" : "") }
        if let at { flags += " --resume-session-at " + Host.quote(at) }
        for dir in dirs { flags += " --add-dir " + Host.quote(dir) }
        let claude = "claude -p --input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio --thinking-display summarized --prompt-suggestions true --include-partial-messages --replay-user-messages" + flags + extra
        if host == "local" {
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
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            Task { @MainActor in self?.receive(data) }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.ended = true
                self.working = false
                for (_, done) in self.waiting { done.resume(returning: (.null, "The session has ended.")) }
                self.waiting = [:]
            }
        }
        do { try process.run() } catch { ended = true; return }
        if let resume { Task { await load(resume) } }
        write(StreamInput.initialize(id: "init"))
        write(StreamInput.attach(id: "attach", client: Self.client, columns: columns, rows: 40))
        askPanel()
    }

    func resize(columns: Int) {
        guard columns > 20, columns != self.columns else { return }
        self.columns = columns
        guard process.isRunning else { return }
        panelAsked = false
        askPanel()
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !ended else { return }
        add(.you, text)
        suggestion = ""
        working = true
        write(StreamInput.message(text))
    }

    /// Sends the words with what is attached: pictures in the message, other files copied to the machine first and
    /// named in it by their path there.
    func send(_ text: String, with attachments: [Attachment]) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ended, !text.isEmpty || !attachments.isEmpty else { return }
        guard !attachments.isEmpty else { send(text); return }
        var images: [(mediaType: String, data: Data)] = []
        var pictures: [NSImage] = []
        var paths: [String] = []
        var names: [String] = []
        working = true
        for attachment in attachments {
            switch attachment.kind {
            case .picture(let type, let data):
                images.append((type, data))
                if let preview = attachment.preview { pictures.append(preview) }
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
        add(.you, text) { $0.pictures = pictures; $0.files = names }
        // Replayed, the message comes back with the paths: the row matches it on those words.
        if let i = rows.indices.last { rows[i].text = text; echoes[words] = rows[i].id }
        suggestion = ""
        write(StreamInput.message(words, images: images))
    }

    /// Messages whose words differ from the row's, by those words: the row their echo belongs to.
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
        guard process.isRunning else { return (.null, "The session has ended.") }
        next += 1
        let id = "desk-\(next)"
        return await withCheckedContinuation { done in
            waiting[id] = done
            write(StreamInput.control(id: id, subtype, fields))
        }
    }

    /// Stops Claude's turn, as Escape does in the terminal.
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

    /// The conversation so far, read from the file Claude Code keeps for it on the host.
    private func load(_ id: String) async {
        let (ok, output) = await Host.run(host, "tail -c 4000000 ~/.claude/projects/*/\(Host.quote(id + ".jsonl")) 2>/dev/null")
        guard ok else { note("Could not read the earlier conversation."); return }
        var earlier = Transcript.messages(jsonl: Data(output.utf8), limit: 400)
        if let before, let cut = earlier.firstIndex(where: { $0.id == before }) { earlier = Array(earlier[..<cut]) }
        var restored: [Row] = []
        let jsonl = Data(output.utf8)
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
                if message.image == true, let picture = Transcript.image(jsonl: jsonl, row: message.id).flatMap({ NSImage(data: $0.data) }) {
                    restored[last].pictures.append(picture)
                } else if message.image != true {
                    let (files, words) = AttachedFiles.split(message.text)
                    restored[last].files += files
                    restored[last].text += (restored[last].text.isEmpty ? "" : "\n") + words
                }
                continue
            }
            var row = Row(id: -1000 - i, kind: kind, text: message.text)
            if kind == .tool { row.tool = message.text; row.text = ""; row.state = .done }
            if kind == .you {
                row.uuid = uuid
                if message.image == true {
                    row.text = ""
                    if let picture = Transcript.image(jsonl: jsonl, row: message.id).flatMap({ NSImage(data: $0.data) }) {
                        row.pictures = [picture]
                    }
                } else {
                    (row.files, row.text) = AttachedFiles.split(message.text)
                }
            }
            restored.append(row)
        }
        rows.insert(contentsOf: restored, at: 0)
    }

    func answer(allow: Bool) {
        guard let ask else { return }
        write(StreamInput.answer(request: ask.id, allow: allow, input: ask.input))
        self.ask = nil
    }

    private func askPanel() {
        guard !panelAsked else { return }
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
        try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    private func receive(_ data: Data) {
        if data.isEmpty { return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...end)
            log("<", line)
            for event in StreamEvent.parse(line) { apply(event) }
        }
    }

    private func apply(_ event: StreamEvent) {
        switch event {
        case .ready(let session, let model):
            self.model = model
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
        case .echo(let uuid, let text):
            if let id = echoes.removeValue(forKey: text), let i = rows.firstIndex(where: { $0.id == id }) { rows[i].uuid = uuid }
            else if let i = rows.lastIndex(where: { $0.kind == .you && $0.uuid.isEmpty && $0.text == text }) { rows[i].uuid = uuid }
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
