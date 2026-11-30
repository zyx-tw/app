import Foundation
import Observation
import ZyxKit

/// One Claude Code session in `stream-json` mode, on the host named by `ZYX_DESK_HOST`
/// (an ssh alias, `sandbox` by default; `local` runs it on this Mac).
@MainActor @Observable
final class Session {
    enum Row: Identifiable {
        case you(id: Int, text: String)
        case claude(id: Int, text: String)
        case tool(id: Int, toolID: String, name: String, summary: String, state: ToolState)

        var id: Int {
            switch self {
            case .you(let id, _), .claude(let id, _), .tool(let id, _, _, _, _): id
            }
        }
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
    private(set) var ended = false

    let host: String
    let folder: String
    private let process = Process()
    private let input = Pipe()
    private var buffer = Data()
    private var next = 0
    private var panelAsked = false
    private static let client = "zyx-desk"
    /// The panel's width in cells, from the window: mods fit their panels to it.
    private(set) var columns = 120

    init() {
        let env = ProcessInfo.processInfo.environment
        host = env["ZYX_DESK_HOST"] ?? "sandbox"
        folder = env["ZYX_DESK_DIR"] ?? "~"
    }

    func start() {
        let claude = "claude -p --input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio"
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
        // For a check without typing: the first message, sent at once.
        if let first = ProcessInfo.processInfo.environment["ZYX_DESK_PROMPT"] { send(first) }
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
        add(.you(id: 0, text: text))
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

    private func write(_ line: String) {
        try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    private func receive(_ data: Data) {
        if data.isEmpty { return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...end)
            for event in StreamEvent.parse(line) { apply(event) }
        }
    }

    private func apply(_ event: StreamEvent) {
        switch event {
        case .ready(_, let model):
            self.model = model
        case .text(let text):
            add(.claude(id: 0, text: text))
        case .tool(let id, let name, let summary):
            add(.tool(id: 0, toolID: id, name: name, summary: summary, state: .running))
        case .toolResult(let id, _, let failed):
            if let i = rows.lastIndex(where: { if case .tool(_, id, _, _, _) = $0 { true } else { false } }),
               case .tool(let row, _, let name, let summary, _) = rows[i] {
                rows[i] = .tool(id: row, toolID: id, name: name, summary: summary, state: failed ? .failed : .done)
            }
        case .ask(let request, let tool, let summary, let input):
            ask = Ask(id: request, tool: tool, summary: summary, input: input)
        case .invalidate:
            askPanel()
        case .panel(_, let tree):
            panel = tree
            panelAsked = false
        case .done:
            working = false
        }
    }

    private func add(_ row: Row) {
        next += 1
        switch row {
        case .you(_, let text): rows.append(.you(id: next, text: text))
        case .claude(_, let text): rows.append(.claude(id: next, text: text))
        case .tool(_, let toolID, let name, let summary, let state):
            rows.append(.tool(id: next, toolID: toolID, name: name, summary: summary, state: state))
        }
    }
}
