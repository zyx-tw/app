import Foundation
import Observation
import ZyxKit

/// One Claude Code session in `stream-json` mode, on the host named by `ZYX_DESK_HOST`
/// (an ssh alias, `sandbox` by default; `local` runs it on this Mac).
@MainActor @Observable
final class Session: Identifiable {
    let id = UUID()
    struct Row: Identifiable {
        enum Kind { case you, claude, thinking, tool }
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
    }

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
    /// The slash commands this session takes, from Claude Code's first message.
    private(set) var commands: [String] = []
    /// What the person sent, oldest first, for Up and for Escape twice.
    var sent: [String] { rows.filter { $0.kind == .you }.map(\.text) }
    private(set) var ended = false
    /// What the person will likely type next: Claude's guess after a turn, or one of Claude Code's examples at the start.
    private(set) var suggestion = ["fix typecheck errors", "how does this project work?", "write a test for the last change",
                                   "how do I log an error?"].randomElement()!

    let host: String
    let folder: String
    /// The tab's name: the conversation's first message, or "New Session" until there is one.
    var title: String {
        guard let text = rows.first(where: { $0.kind == .you })?.text else { return "New Session" }
        return text.split(separator: "\n").first.map(String.init) ?? text
    }
    /// Where the session runs, as the tab's tooltip shows it.
    var place: String { "\(host):\(folder)" }
    private let process = Process()
    private let input = Pipe()
    private var buffer = Data()
    private var next = 0
    private var panelAsked = false
    private static let client = "zyx-desk"
    /// The panel's width in cells, from the window: mods fit their panels to it.
    private(set) var columns = 120

    /// The first message, sent as soon as the session starts; a new tab has none and waits for the person.
    private let first: String?

    init(first: String? = nil) {
        let env = ProcessInfo.processInfo.environment
        host = env["ZYX_DESK_HOST"] ?? "sandbox"
        folder = env["ZYX_DESK_DIR"] ?? "~"
        self.first = first
    }

    func start() {
        // `ZYX_DESK_FLAGS` adds flags, such as `--plugin-dir` to try a mod before it ships.
        let extra = ProcessInfo.processInfo.environment["ZYX_DESK_FLAGS"].map { " " + $0 } ?? ""
        let claude = "claude -p --input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio --thinking-display summarized --prompt-suggestions true --include-partial-messages" + extra
        if host == "local" {
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", "cd \(folder) && CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 exec \(claude)"]
        } else {
            // The env file holds what the mods need (their tokens) and turns mods on.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-T", host,
                                 "set -a; [ -f ~/.config/zyx/claude.env ] && . ~/.config/zyx/claude.env; set +a; cd \(folder) && exec \(claude)"]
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
            Task { @MainActor in self?.ended = true; self?.working = false }
        }
        do { try process.run() } catch { ended = true; return }
        write(StreamInput.initialize(id: "init"))
        write(StreamInput.attach(id: "attach", client: Self.client, columns: columns, rows: 40))
        askPanel()
        if let first { send(first) }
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
        case .ready(_, let model):
            self.model = model
        case .commands(let names):
            commands = names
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
        case .invalidate:
            askPanel()
        case .panel(_, let tree):
            panel = tree
            panelAsked = false
        case .done:
            close()
            working = false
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
