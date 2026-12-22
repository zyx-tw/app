import Foundation
import Testing
@testable import RemoteHost
import ZyxKit

/// Each call that starts a child, hundreds of times over, holds as many descriptors after as before (issue #455): when
/// the child answers, fails, says nothing sensible or is not there. On Linux, where kilod runs: CI's `descriptors` job.
@Suite(.serialized) struct DescriptorTests {
    static let times = 300

    /// As kilod does at its start: a child may end before it read what it is sent.
    init() { signal(SIGPIPE, SIG_IGN) }

    /// A program of `body`, in a folder of its own.
    private func program(_ body: String) throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("child-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("program")
        try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    @Test func aChildsOutputAndStatusComeBack() throws {
        #expect(Child.run("/bin/cat", [], input: Data("words".utf8), within: 10)?.output == Data("words".utf8))
        #expect(Child.run(try program("exit 3"), [], within: 10)?.status == 3)
        #expect(Child.run(try program("kill -9 $$"), [], within: 10)?.status == 137)
        #expect(Child.run("/no/such/program", [], within: 10) == nil)
        // More than a pipe holds, both ways at once.
        let long = Data(repeating: 0x61, count: 1 << 20)
        #expect(Child.run("/bin/cat", [], input: long, within: 20)?.output == long)
        #expect(Child.run("/bin/cat", [], input: long, within: 20, most: 1000) == nil)
        // One that reads nothing of a long input still answers.
        #expect(Child.run(try program("echo done"), [], input: long, within: 20)?.output == Data("done\n".utf8))
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let said = Child.run("/bin/pwd", ["-P"], environment: ["A": "b"], folder: folder, within: 10)?.output
        #expect(said.map { String(decoding: $0, as: UTF8.self) } == folder.path + "\n")
    }

    /// Past its deadline a child is stopped, one that ignores the asking too, and the caller is not held.
    @Test func aChildThatHangsIsStopped() throws {
        let began = Date()
        #expect(Child.run(try program("trap '' TERM; while :; do sleep 0.1; done"), [], within: 0.5) == nil)
        #expect(!Child.ask("/bin/cat", [], input: Data("no\n".utf8), within: 0.5) { _ in false })
        #expect(Date().timeIntervalSince(began) < 8)
    }

    #if os(Linux)
    /// Runs `call` many times, a few at once as kilod's threads do, and compares the descriptors held.
    private func flat(_ name: String, times: Int = times, _ call: @escaping @Sendable () -> Void) {
        call()
        let before = Descriptors.kinds()
        DispatchQueue.concurrentPerform(iterations: times) { _ in call() }
        // What is not kilod's: Foundation and the pool behind it may open a few of their own once.
        let after = Descriptors.kinds()
        let grown = after.values.reduce(0, +) - before.values.reduce(0, +)
        print("descriptors: \(name) x\(times): \(before) -> \(after)")
        #expect(grown <= 8, "\(name) left \(grown) descriptors after \(times) calls: \(before) -> \(after)")
        #expect((after["pipe"] ?? 0) <= (before["pipe"] ?? 0), "\(name) left pipes")
    }

    /// The test runner leaves descriptors of its own open to every child: those are expected, and no other.
    @Test func aChildHoldsOnlyItsOwnThreeStreams() throws {
        let passed = (0..<1024).filter { let flags = fcntl(Int32($0), F_GETFD); return flags >= 0 && flags & FD_CLOEXEC == 0 }
        let said = Child.run("/bin/ls", ["/proc/self/fd"], within: 10)?.output ?? Data()
        let held = String(decoding: said, as: UTF8.self).split(separator: "\n").compactMap { Int($0) }
        // One more is `ls` reading the folder.
        #expect(Set(held).subtracting(passed).subtracting([0, 1, 2]).count == 1, "held \(held), passed on \(passed)")
    }

    @Test func readingAnAccountsUsageLeavesNothingOpen() throws {
        // As Claude Code: answers, and stays until it is stopped.
        let usage = #"{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":{"rate_limits":{}}}}"#
        let good = try program("read -r line; echo '\(usage)'; exec sleep 60")
        #expect(Account.limit(of: "a", claudeAs: good) != nil)
        flat("Account.limit") { _ = Account.limit(of: "a", claudeAs: good) }
        let silent = try program("exit 1")
        flat("Account.limit, failing") { _ = Account.limit(of: "a", claudeAs: silent) }
        flat("Account.limit, not there") { _ = Account.limit(of: "a", claudeAs: "/no/such/program") }
    }

    @Test func readingTheAccountLeavesNothingOpen() throws {
        let line = { (id: String) in #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(id)","response":{}}}"# }
        let good = try program("read -r line; echo '\(line("list_models"))'; echo '\(line("get_usage"))'; exec sleep 60")
        flat("Account.ask") { _ = Account.ask(good) }
        setenv("ZYX_CODEX", try program(#"read -r a; read -r b; read -r c; echo '{"id":2,"result":{}}'; exec sleep 60"#), 1)
        defer { unsetenv("ZYX_CODEX") }
        flat("Account.codexLimits") { _ = Account.codexLimits() }
    }

    @Test func theOtherCallsLeaveNothingOpen() throws {
        setenv("KILO_LIFE", try program("echo '{}'"), 1)
        defer { unsetenv("KILO_LIFE") }
        flat("LifeStore.read") { _ = LifeStore.read() }
        let echo = try program("echo $2")
        #expect(RemoteServer.ask(["whois", "--json"], of: echo) == Data("--json\n".utf8))
        flat("RemoteServer.ask") { _ = RemoteServer.ask(["whois", "--json"], of: echo) }
        let keep = try program("cat > /dev/null")
        #expect(Headless.store("value", as: "name", in: keep))
        flat("Headless.store") { _ = Headless.store("value", as: "name", in: keep) }
        // As a push, with a stand-in for curl that could not connect: it prints its two lines and fails.
        let curl = try program("printf '\\n\\n000'; exit 7")
        #expect(Child.run(curl, ["--config", "none"], within: 5)?.output == Data("\n\n000".utf8))
        flat("a push's curl") { _ = Child.run(curl, ["--config", "none"], within: 5) }
        flat("a child past its deadline", times: 40) { _ = Child.run("/bin/sleep", ["60"], within: 0.05) }
    }
    #endif
}
