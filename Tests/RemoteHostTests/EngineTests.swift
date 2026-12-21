import Foundation
import Testing
@testable import RemoteHost
import ZyxKit

/// A tab opened with no engine named is Claude Code's, exactly as before there was another.
@Suite struct EngineTests {
    private func flags(_ engine: String?, account: String? = "a@b") -> [String] {
        Headless.flags(id: "i", engine: engine, projects: "/p", config: "/c", claudeAs: "/as", resume: true, account: account,
                       model: "fable", effort: "high", plugins: ["x@y": false], voice: nil, note: "n", mcp: "m")
    }

    @Test func claudeCodeIsStartedWithTheFlagsItAlwaysHad() {
        #expect(flags(nil) == ["--session", "i", "--projects", "/p", "--config", "/c", "--claude-as", "/as", "--resume", "--account", "a@b",
                               "--model", "fable", "--effort", "high", "--plugins", #"{"x@y":false}"#, "--note", "n", "--mcp", "m"])
    }

    @Test func theHostsPermissionModeGoesToClaudeCodeOnly() {
        let claude = Headless.flags(id: "i", engine: nil, projects: "/p", config: "/c", claudeAs: "/as", resume: false, account: nil,
                                    model: nil, effort: nil, plugins: nil, voice: nil, note: nil, mcp: nil, mode: "auto")
        #expect(claude.suffix(2) == ["--permission-mode", "auto"])
        let codex = Headless.flags(id: "i", engine: "codex", projects: "/p", config: "/c", claudeAs: "/as", resume: false, account: nil,
                                   model: nil, effort: nil, plugins: nil, voice: nil, note: nil, mcp: nil, mode: "auto")
        #expect(!codex.contains("--permission-mode"))
    }

    @Test func codexGetsNothingOfClaudes() {
        let given = flags("codex")
        #expect(given.contains("--engine") && given.contains("codex"))
        for flag in ["--account", "--config", "--claude-as", "--plugins"] { #expect(!given.contains(flag)) }
    }

    @Test func aTabFileFromBeforeEnginesReadsAsClaudes() throws {
        let old = Data(#"[{"id":"i","opened":1}]"#.utf8)
        let tabs = try JSONDecoder().decode([Headless.Tab].self, from: old)
        #expect(tabs.first?.engine == nil)
        #expect(!String(decoding: try JSONEncoder().encode(tabs), as: UTF8.self).contains("engine"))
    }

    @Test func aSessionNamesItsEngineOnlyWhenItIsNotClaudes() throws {
        var one = RemoteSession(id: "i", name: "n", status: "Idle", working: false, waiting: false, since: 0)
        #expect(!String(decoding: try JSONEncoder().encode(one), as: UTF8.self).contains("engine"))
        one.engine = "codex"
        #expect(try JSONDecoder().decode(RemoteSession.self, from: JSONEncoder().encode(one)).engine == "codex")
    }
}

struct PhoneReplyTests {
    @Test func kilodPutsTheQuoteBeforeThePathsAndTheWords() {
        let quote = Quote(author: .kilo, text: "要我改哪一份？")
        let message = RemoteServer.message(paths: ["/home/u/.cache/desk/uploads/a.pdf"], text: "這份", quote: quote)
        #expect(message == "<reply-to author=\"kilo\">要我改哪一份？</reply-to>\n\n/home/u/.cache/desk/uploads/a.pdf\n這份")
        #expect(Quote.split(message).quote == quote)
        #expect(RemoteServer.message(paths: [], text: "這份", quote: nil) == "這份")
        // A command stays one, files or not.
        #expect(RemoteServer.message(paths: ["/tmp/a.pdf"], text: "/model", quote: quote) == "/tmp/a.pdf\n/model")
    }
}
