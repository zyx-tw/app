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

    /// A `claude -p` that only answers control requests: no MCP servers and no hooks.
    private static let flags = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                "--no-session-persistence", "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]

    /// kilod started from inside Claude Code passes on its marks, and Claude Code then will not run inside itself.
    private static var environment: [String: String] {
        ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE_CODE_") && $0.key != "CLAUDECODE" }
    }

    static func ask(_ claude: String? = claude) -> RemoteAccount? {
        guard let claude else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let requests = ["list_models", "get_usage"].map { StreamInput.control(id: $0, $0) + "\n" }.joined()
        // The answers, by request, a failed one too, so a failure ends the wait; whatever else Claude Code writes
        // is passed over. The two answers are a few kilobytes: a line past `Child.ask`'s most is not one of them.
        var answers: [String: JSON] = [:]
        var answered = Set<String>()
        Child.ask(claude, flags, environment: environment, folder: folder, input: Data(requests.utf8), within: 20) { line in
            guard let json = try? JSONDecoder().decode(JSON.self, from: line),
                  json["type"]?.string == "control_response", let response = json["response"],
                  let id = response["request_id"]?.string else { return false }
            answered.insert(id)
            if response["subtype"]?.string == "success" { answers[id] = response["response"] }
            return answered.count == 2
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
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var said: Usage?
        Child.ask(claudeAs, [account] + flags, environment: environment, folder: folder,
                  input: Data((StreamInput.control(id: "usage", "get_usage") + "\n").utf8), within: 20) { line in
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "control_response",
                  let response = object["response"] as? [String: Any], response["request_id"] as? String == "usage"
            else { return false }
            if response["subtype"] as? String == "success", let usage = response["response"] as? [String: Any],
               let limits = usage["rate_limits"] as? [String: Any] { said = Usage(limits) }
            return true
        }
        return said
    }
}

extension Account {
    /// Codex's own limits, from a `codex app-server` that answers one request and is stopped: no thread, no turn, so it
    /// spends nothing. Empty when Codex is not installed, not signed in or does not answer in 15 seconds.
    static func codexLimits() -> [RemoteLimit] {
        let given = ProcessInfo.processInfo.environment["ZYX_CODEX"].flatMap { $0.isEmpty ? nil : $0 }
        let program = given ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex").path
        guard FileManager.default.isExecutableFile(atPath: program) else { return [] }
        let requests = [#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"kilo","title":"kilo","version":"1"}}}"#,
                        #"{"method":"initialized"}"#, #"{"id":2,"method":"account/rateLimits/read","params":{}}"#]
        var limits: [RemoteLimit] = []
        Child.ask(program, ["app-server"], input: Data(requests.map { $0 + "\n" }.joined().utf8), within: 15) { line in
            guard let json = try? JSONDecoder().decode(JSON.self, from: line), json["id"]?.number == 2 else { return false }
            limits = RemoteLimit.codex(json["result"])
            return true
        }
        return limits
    }
}
