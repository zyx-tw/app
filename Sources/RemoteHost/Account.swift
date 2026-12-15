import Foundation
import ZyxKit

/// The models Claude Code offers and the account's usage limits, read from Claude Code itself: a `claude -p` that
/// answers two control requests and is stopped, so nothing is sent to a model. Kept for a minute; a failure is
/// kept for 30 seconds, so a Claude Code that keeps failing is not started for every request.
/// Only the remote's one queue for slow answers calls it, so one read runs at a time.
public enum Account {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: (at: Date, account: RemoteAccount?)?

    /// The folder the reading `claude -p` runs in: the island and the phone leave out the session it writes there.
    public static let folder = Agent.accountFolder

    private static let claude = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude").path,
        "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
    ].first { FileManager.default.isExecutableFile(atPath: $0) }

    /// The account as last read, read again when it is older than a minute; nil when Claude Code did not answer.
    public static func read() -> RemoteAccount? {
        lock.lock()
        if let kept, Date().timeIntervalSince(kept.at) < (kept.account == nil ? 30 : 60) { lock.unlock(); return kept.account }
        lock.unlock()
        // Codex is asked beside it: its limits show under Claude Code's, and a Codex that does not answer takes nothing away.
        nonisolated(unsafe) var codex: [RemoteLimit] = []
        let asked = DispatchGroup()
        DispatchQueue.global().async(group: asked) { codex = codexLimits() }
        let claude = ask()
        asked.wait()
        let account = claude.map { RemoteAccount(models: $0.models, limits: $0.limits + codex) }
        lock.lock()
        kept = (Date(), account)
        lock.unlock()
        return account
    }

    /// Asks Claude Code to stop, and makes it stop when it has not after 2 seconds.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(pid, SIGKILL) } }
    }

    private static func ask() -> RemoteAccount? {
        guard let claude else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claude)
        // No MCP servers and no hooks: only the two answers are wanted.
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                             "--no-session-persistence", "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        process.currentDirectoryURL = folder
        // zyx started from inside Claude Code passes on its marks, and Claude Code then will not run inside itself.
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE_CODE_") && $0.key != "CLAUDECODE" }
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        defer { stop(process) }
        // The deadline stops Claude Code itself: its output then ends, and the read below returns.
        let timer = DispatchWorkItem { stop(process) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timer)
        defer { timer.cancel() }
        for request in ["list_models", "get_usage"] {
            try? input.fileHandleForWriting.write(contentsOf: Data((StreamInput.control(id: request, request) + "\n").utf8))
        }
        // The answers, by request, a failed one too, so a failure ends the wait; whatever else Claude Code writes
        // is passed over.
        var answers: [String: JSON] = [:]
        var answered = Set<String>()
        var buffer = Data()
        let reader = output.fileHandleForReading
        while answered.count < 2 {
            guard let chunk = reader.nextChunk(), !chunk.isEmpty else { break }
            buffer.append(chunk)
            // The two answers are a few kilobytes: a line this long is not one of them.
            if buffer.count > 4 << 20 { break }
            while let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<end]
                buffer.removeSubrange(buffer.startIndex...end)
                guard let json = try? JSONDecoder().decode(JSON.self, from: line),
                      json["type"]?.string == "control_response", let response = json["response"],
                      let id = response["request_id"]?.string else { continue }
                answered.insert(id)
                if response["subtype"]?.string == "success" { answers[id] = response["response"] }
            }
        }
        guard answers["list_models"] != nil else { return nil }
        return RemoteAccount(models: answers["list_models"], usage: answers["get_usage"])
    }
}

extension Account {
    /// What an account's own usage says of its limits, the whole account's and each model's own, read from Claude
    /// Code under that account (`claude-as`): nil when Claude Code did not say. Claude Code answers `get_usage` itself
    /// and sends nothing to a model; this is no tab and no turn. Takes a few seconds; never call it holding a lock.
    public static func limit(of account: String, claudeAs: String) -> Usage? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claudeAs)
        process.arguments = [account, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                             "--no-session-persistence", "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        process.currentDirectoryURL = folder
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE_CODE_") && $0.key != "CLAUDECODE" }
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        defer { stop(process) }
        let timer = DispatchWorkItem { stop(process) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timer)
        defer { timer.cancel() }
        try? input.fileHandleForWriting.write(contentsOf: Data((StreamInput.control(id: "usage", "get_usage") + "\n").utf8))
        var buffer = Data()
        let reader = output.fileHandleForReading
        while true {
            guard let chunk = reader.nextChunk(), !chunk.isEmpty, buffer.count <= 4 << 20 else { return nil }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<end]
                buffer.removeSubrange(buffer.startIndex...end)
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      object["type"] as? String == "control_response",
                      let response = object["response"] as? [String: Any], response["request_id"] as? String == "usage"
                else { continue }
                guard response["subtype"] as? String == "success", let usage = response["response"] as? [String: Any],
                      let limits = usage["rate_limits"] as? [String: Any] else { return nil }
                return Usage(limits)
            }
        }
    }
}

extension Account {
    /// Codex's own limits, from a `codex app-server` that answers one request and is stopped: no thread, no turn, so it
    /// spends nothing. Empty when Codex is not installed, not signed in or does not answer in 15 seconds.
    static func codexLimits() -> [RemoteLimit] {
        let given = ProcessInfo.processInfo.environment["ZYX_CODEX"].flatMap { $0.isEmpty ? nil : $0 }
        let program = given ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex").path
        guard FileManager.default.isExecutableFile(atPath: program) else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = ["app-server"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        defer { stop(process) }
        let timer = DispatchWorkItem { stop(process) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timer)
        defer { timer.cancel() }
        for line in [#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"kilo","title":"kilo","version":"1"}}}"#,
                     #"{"method":"initialized"}"#, #"{"id":2,"method":"account/rateLimits/read","params":{}}"#] {
            try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }
        var buffer = Data()
        while let chunk = output.fileHandleForReading.nextChunk(), !chunk.isEmpty, buffer.count <= 4 << 20 {
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<end]
                buffer.removeSubrange(buffer.startIndex...end)
                if let json = try? JSONDecoder().decode(JSON.self, from: line), json["id"]?.number == 2 { return RemoteLimit.codex(json["result"]) }
            }
        }
        return []
    }
}
