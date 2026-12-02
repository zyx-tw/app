import Foundation
import ZyxKit

/// Claude Code sessions this host runs itself in `stream-json` mode, with no terminal: for a host nobody sits at,
/// such as kilo. Set `ZYX_HEADLESS=1` to use them in place of tmux.
///
/// A conversation is its transcript: a session that is not running is listed from it, and a message to it starts
/// Claude Code again with `--resume`. A question Claude asks before a tool comes as structured data; the phone
/// sees it as the dialog Claude Code would draw, so the same screen answers both kinds of host.
public final class Headless: @unchecked Sendable {
    public static let shared = Headless()
    public static var on: Bool { ProcessInfo.processInfo.environment["ZYX_HEADLESS"] == "1" }

    private let lock = NSLock()
    private var runs: [String: Run] = [:]
    /// Names and times read from transcripts, by file, while the file is unchanged.
    private var titles: [String: (changed: Date, name: String)] = [:]
    /// The conversations the person ended: left out of the list, kept on disk so they stay ended after a restart.
    private var closed: Set<String> = Headless.loadClosed()

    private static let closedFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/zyx/closed.json")

    private static func loadClosed() -> Set<String> {
        guard let data = try? Data(contentsOf: closedFile), let ids = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(ids)
    }

    /// Must hold the lock.
    private func saveClosed() {
        try? FileManager.default.createDirectory(at: Self.closedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(closed.sorted()) { try? data.write(to: Self.closedFile, options: .atomic) }
    }

    /// Ends a conversation, as /exit does in the terminal: its Claude Code stops, and it leaves the list.
    func end(_ id: String) -> Bool {
        lock.lock()
        let run = runs[id]
        guard run != nil || file(id) != nil else { lock.unlock(); return false }
        // A turn under way or a question waiting is not ended from afar.
        if let run, run.working || run.ask != nil { lock.unlock(); return false }
        runs[id] = nil
        closed.insert(id.lowercased())
        saveClosed()
        lock.unlock()
        run?.process.terminate()
        return true
    }

    /// The account folder the sessions run under: the first `~/.claude-<name>`, the one `claude-as` keeps, else `~/.claude`.
    static let account: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []).sorted()
        let own = names.first { $0.hasPrefix(".claude-") && !$0.hasSuffix(".json") && !$0.hasSuffix(".bak") }
        return home.appendingPathComponent(own ?? ".claude").resolvingSymlinksInPath()
    }()
    /// Where the conversations of the home folder are kept.
    static var folder: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return account.appendingPathComponent("projects")
            .appendingPathComponent(home.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-"))
    }

    /// A question Claude Code waits on before a tool.
    struct Ask {
        let request: String
        let tool: String
        let input: [String: Any]
        /// For AskUserQuestion: the questions, and the answers given so far.
        var questions: [[String: Any]] = []
        var answers: [String: String] = [:]
    }

    final class Run: @unchecked Sendable {
        let id: String
        let process: Process
        let input: FileHandle
        var working = false
        var ask: Ask?
        var since = Date().timeIntervalSince1970 * 1000
        init(id: String, process: Process, input: FileHandle) {
            self.id = id
            self.process = process
            self.input = input
        }
    }

    // MARK: Listing

    /// The running sessions first, then the latest conversations in the home folder, newest first.
    public func list(limit: Int = 30) -> [RemoteSession] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "jsonl" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        lock.lock(); defer { lock.unlock() }
        var listed: [RemoteSession] = runs.values.sorted { $0.since > $1.since }.map { run in
            session(run.id, run: run, name: file(run.id).map { name(of: $0.0, changed: $0.1) } ?? "新 session")
        }
        for (url, changed) in files.prefix(limit) {
            let id = url.deletingPathExtension().lastPathComponent
            guard runs[id] == nil, !closed.contains(id) else { continue }
            let title = name(of: url, changed: changed)
            // A conversation with nothing said in it is no conversation to come back to.
            guard !title.isEmpty else { continue }
            listed.append(RemoteSession(id: id, name: title, status: "Idle", working: false, waiting: false,
                                        since: changed.timeIntervalSince1970 * 1000))
        }
        return listed
    }

    private func session(_ id: String, run: Run, name: String) -> RemoteSession {
        let status = run.ask != nil ? "Needs you" : run.working ? "Working" : "Idle"
        return RemoteSession(id: id, name: name, status: status, working: run.working && run.ask == nil,
                             waiting: run.ask != nil, since: run.since)
    }

    public func session(_ id: String) -> RemoteSession? {
        lock.lock(); defer { lock.unlock() }
        if let run = runs[id] {
            return session(id, run: run, name: file(id).map { name(of: $0.0, changed: $0.1) } ?? "新 session")
        }
        guard let (url, changed) = file(id) else { return nil }
        return RemoteSession(id: id, name: name(of: url, changed: changed), status: "Idle", working: false,
                             waiting: false, since: changed.timeIntervalSince1970 * 1000)
    }

    /// The transcript of a conversation in the home folder, by an id that is a UUID.
    func file(_ id: String) -> (URL, Date)? {
        guard UUID(uuidString: id) != nil else { return nil }
        let url = Self.folder.appendingPathComponent("\(id.lowercased()).jsonl")
        guard let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return nil }
        return (url, changed)
    }

    /// The name a person gave the conversation, else the start of its first message.
    private func name(of url: URL, changed: Date) -> String {
        if let known = titles[url.path], known.changed == changed { return known.name }
        var title = ""
        var first = ""
        if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                if record["type"] as? String == "custom-title", let named = record["customTitle"] as? String { title = named }
                if first.isEmpty, record["type"] as? String == "user", record["isMeta"] as? Bool != true,
                   let message = record["message"] as? [String: Any] {
                    let said = (message["content"] as? String)
                        ?? (message["content"] as? [[String: Any]])?.first { $0["type"] as? String == "text" }?["text"] as? String
                    if let said, !said.hasPrefix("<") { first = String(said.prefix(40)) }
                }
            }
        }
        let name = (title.isEmpty ? first : title).trimmingCharacters(in: .whitespacesAndNewlines)
        titles[url.path] = (changed, name)
        return name
    }

    // MARK: Running

    /// Starts a new conversation and returns its id.
    public func create() -> String? {
        let id = UUID().uuidString.lowercased()
        return start(id, resume: false) ? id : nil
    }

    /// Starts Claude Code for this conversation, new or resumed. Must not hold the lock.
    private func start(_ id: String, resume: Bool) -> Bool {
        let claude = ProcessInfo.processInfo.environment["ZYX_CLAUDE"].flatMap { $0.isEmpty ? nil : $0 } ?? "claude"
        let flags = "-p --input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio "
            + (resume ? "--resume " : "--session-id ") + id
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-lc", "exec \(claude) \(flags)"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let run = Run(id: id, process: process, input: input.fileHandleForWriting)
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            if self.runs[id] === run { self.runs[id] = nil }
            self.lock.unlock()
        }
        do { try process.run() } catch { return false }
        lock.lock(); runs[id] = run; lock.unlock()
        write(run, ["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "initialize"]])
        let reader = output.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var pending = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = pending[pending.startIndex..<end]
                    pending = Data(pending[pending.index(after: end)...])
                    if let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { self?.take(event, in: run) }
                }
            }
        }
        return true
    }

    private func write(_ run: Run, _ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        try? run.input.write(contentsOf: data)
    }

    /// What Claude Code says on its output: a turn under way, a question before a tool, a turn done.
    private func take(_ event: [String: Any], in run: Run) {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970 * 1000
        switch event["type"] as? String {
        case "assistant":
            if !run.working { run.working = true; run.since = now }
        case "result":
            run.working = false
            run.ask = nil
            run.since = now
        case "control_request":
            guard let request = event["request"] as? [String: Any], request["subtype"] as? String == "can_use_tool",
                  let id = event["request_id"] as? String else { return }
            let input = request["input"] as? [String: Any] ?? [:]
            var ask = Ask(request: id, tool: request["tool_name"] as? String ?? "", input: input)
            if ask.tool == "AskUserQuestion" { ask.questions = input["questions"] as? [[String: Any]] ?? [] }
            run.ask = ask
            run.since = now
        default:
            break
        }
    }

    /// Sends the person's words, starting Claude Code for the conversation if it is not running.
    public func send(_ text: String, to id: String) -> Bool {
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == "/exit" { return end(id) }
        lock.lock()
        // Words to an ended conversation bring it back.
        if closed.remove(id.lowercased()) != nil { saveClosed() }
        var run = runs[id]
        lock.unlock()
        if run == nil {
            guard file(id) != nil, start(id, resume: true) else { return false }
            lock.lock(); run = runs[id]; lock.unlock()
        }
        guard let run else { return false }
        lock.lock()
        let busy = run.ask != nil
        if !busy { run.working = true; run.since = Date().timeIntervalSince1970 * 1000 }
        lock.unlock()
        // A question waits on its answer, not on more words.
        guard !busy else { return false }
        write(run, ["type": "user", "message": ["role": "user", "content": text]])
        return true
    }

    // MARK: The question, as a dialog

    /// The question the session waits on, drawn as Claude Code draws its dialogs, so the phone reads it the same
    /// way. Nil when nothing waits.
    public func screen(_ id: String) -> RemotePane? {
        lock.lock(); defer { lock.unlock() }
        guard let run = runs[id] else { return nil }
        guard let ask = run.ask else { return RemotePane(text: "", waiting: false) }
        let text = Self.draw(ask)
        return RemotePane(captured: text, waiting: true)
    }

    static func draw(_ ask: Ask) -> String {
        var lines = [String(repeating: "─", count: 40)]
        var choices: [String]
        if ask.tool == "AskUserQuestion", let next = ask.questions.first(where: { ask.answers[$0["question"] as? String ?? ""] == nil }) {
            lines.append(" ☐ " + (next["header"] as? String ?? "問題"))
            lines.append("")
            lines.append(next["question"] as? String ?? "")
            lines.append("")
            let options = next["options"] as? [[String: Any]] ?? []
            choices = options.map { option in
                let label = option["label"] as? String ?? ""
                let about = option["description"] as? String ?? ""
                return about.isEmpty ? label : label + "\n" + about
            }
        } else {
            lines.append(" " + ask.tool)
            lines.append("")
            let shown = ask.input["command"] as? String ?? ask.input["file_path"] as? String ?? ask.input["url"] as? String
                ?? ask.input["pattern"] as? String ?? (try? JSONSerialization.data(withJSONObject: ask.input, options: [.sortedKeys]))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? ""
            for line in shown.split(separator: "\n", omittingEmptySubsequences: false).prefix(30) { lines.append("   " + line) }
            if let about = ask.input["description"] as? String { lines.append("   " + about) }
            lines.append("")
            lines.append(" Do you want to proceed?")
            choices = ["Yes", "No"]
        }
        for (index, choice) in choices.prefix(9).enumerated() {
            let parts = choice.split(separator: "\n", maxSplits: 1).map(String.init)
            lines.append((index == 0 ? " ❯ " : "   ") + "\(index + 1). " + parts[0])
            if parts.count > 1 { lines.append("      " + parts[1]) }
        }
        lines.append("")
        lines.append(" Esc to cancel")
        return lines.joined(separator: "\n")
    }

    /// Answers the question with a key, as the dialog would take it: a digit picks, Escape declines. With nothing
    /// asked, Escape stops the turn. The answer goes only to the question the person saw.
    public func press(_ key: RemoteKey, seen: String, in id: String) -> Bool {
        lock.lock()
        guard let run = runs[id] else { lock.unlock(); return false }
        guard var ask = run.ask else {
            lock.unlock()
            guard key == .escape else { return false }
            write(run, ["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"]])
            return true
        }
        guard RemotePane.mark(of: Self.draw(ask)) == seen else { lock.unlock(); return false }
        let digits: [RemoteKey] = [.one, .two, .three, .four, .five, .six, .seven, .eight, .nine]
        var reply: [String: Any]?
        if key == .escape {
            reply = ["behavior": "deny", "message": "The person declined."]
        } else if let picked = digits.firstIndex(of: key) {
            if ask.tool == "AskUserQuestion" {
                guard let next = ask.questions.first(where: { ask.answers[$0["question"] as? String ?? ""] == nil }),
                      let options = next["options"] as? [[String: Any]], picked < options.count else { lock.unlock(); return false }
                ask.answers[next["question"] as? String ?? ""] = options[picked]["label"] as? String ?? ""
                if ask.answers.count < ask.questions.count {
                    run.ask = ask
                    lock.unlock()
                    return true
                }
                var input = ask.input
                input["answers"] = ask.answers
                reply = ["behavior": "allow", "updatedInput": input]
            } else if picked == 0 {
                reply = ["behavior": "allow", "updatedInput": ask.input]
            } else if picked == 1 {
                reply = ["behavior": "deny", "message": "The person declined."]
            }
        }
        guard let reply else { lock.unlock(); return false }
        run.ask = nil
        run.since = Date().timeIntervalSince1970 * 1000
        lock.unlock()
        write(run, ["type": "control_response",
                    "response": ["subtype": "success", "request_id": ask.request, "response": reply]])
        return true
    }
}
