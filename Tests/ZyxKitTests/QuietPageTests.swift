import Foundation
import Testing
@testable import ZyxKit

// A page of the home conversation that begins inside a turn: the turn's start is on an earlier page (issue #431).

private func person(_ uuid: String, _ text: String) -> String {
    #"{"type":"user","uuid":"\#(uuid)","promptId":"\#(uuid)","turnPromptId":"\#(uuid)","turnOrigin":"sdk","message":{"role":"user","content":"\#(text)"}}"#
}

private func kilo(_ uuid: String, _ text: String) -> String {
    #"{"type":"assistant","uuid":"\#(uuid)","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
}

private func tool(_ uuid: String) -> String {
    #"{"type":"assistant","uuid":"\#(uuid)","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(uuid)","name":"Bash","input":{"command":"ls"}}]}}"#
}

private func result(_ uuid: String, turn: String) -> String {
    #"{"type":"user","uuid":"\#(uuid)","promptId":"\#(turn)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"x","content":"ok"}]}}"#
}

private let foreman = Transcript.internal("tab x stopped", from: "foreman")
    .replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")

/// A made-up transcript on disk, and its latest page as kilod reads it with a window of `bytes`.
private struct Cut {
    let file: URL
    let bytes: Int

    init(_ lines: [String], bytes: Int = 600) throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("quiet-page-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        self.bytes = bytes
    }

    var page: (data: Data, base: UInt64) { Transcript.chunk(of: [file], bytes: bytes) }

    var head: Transcript.QuietHead? {
        Transcript.quietHead(before: page.base, since: "") { Transcript.chunk(of: [file], before: $0, bytes: bytes) }
    }

    func history(head: Transcript.QuietHead?) -> [RemoteMessage] {
        Transcript.history(jsonl: page.data, base: page.base, quiet: "", head: head).messages
    }
}

/// A quiet turn of many tools, so a small window falls inside it.
private func quietTurn(tools: Int, ends: String? = "tab x is done") -> [String] {
    var lines = [person("k1", foreman)]
    for i in 0..<tools { lines += [tool("t\(i)"), result("r\(i)", turn: "k1")] }
    if let ends { lines.append(kilo("a9", ends)) }
    return lines
}

@Test func aPageCutInsideAQuietTurnShowsNoToolRows() throws {
    let cut = try Cut([person("p1", "hi"), kilo("a1", "hello")] + quietTurn(tools: 12))
    // The window holds no start of a turn: without reading back, the turn's tools show at its head.
    #expect(!String(decoding: cut.page.data, as: UTF8.self).contains("turnPromptId"))
    #expect(cut.history(head: nil).contains { $0.role == .tool })
    let head = try #require(cut.head)
    #expect(head.quiet)
    #expect(cut.history(head: head).map(\.text) == ["tab x is done"])
}

@Test func aPageCutInsideAQuietTurnStillUnderWayEndsQuiet() throws {
    let cut = try Cut([person("p1", "hi"), kilo("a1", "hello")] + quietTurn(tools: 12, ends: nil))
    #expect(cut.history(head: cut.head).isEmpty)
    #expect(!Transcript.endsQuiet(jsonl: cut.page.data, since: ""))
    #expect(Transcript.endsQuiet(jsonl: cut.page.data, since: "", head: cut.head))
    #expect(Transcript.endsQuiet(file: cut.file, since: ""))
}

@Test func aPageCutInsideThePersonsTurnShowsItsTools() throws {
    var lines = [person("k0", foreman), kilo("a0", "noted"), person("p1", "do it")]
    for i in 0..<12 { lines += [tool("t\(i)"), result("r\(i)", turn: "p1")] }
    let cut = try Cut(lines + [kilo("a9", "done")])
    let head = try #require(cut.head)
    #expect(!head.quiet)
    #expect(cut.history(head: head).contains { $0.role == .tool })
    #expect(!Transcript.endsQuiet(file: cut.file, since: ""))
}

@Test func aQuietTurnTheFirstPageBeginsWithIsQuietFromTheFileStart() throws {
    // No start of a turn before the window but the file's own first line: read back to the start of the file.
    let cut = try Cut(quietTurn(tools: 12), bytes: 400)
    #expect(cut.head?.quiet == true)
    #expect(cut.history(head: cut.head).map(\.text) == ["tab x is done"])
}

@Test func goingOnUnderAnotherAccountReadsBackPastIt() throws {
    var lines = [person("p1", "hi"), kilo("a1", "hello"), person("k1", foreman)]
    for i in 0..<6 { lines += [tool("t\(i)"), result("r\(i)", turn: "k1")] }
    lines.append(person("g1", Transcript.goOn))
    for i in 6..<12 { lines += [tool("t\(i)"), result("r\(i)", turn: "g1")] }
    // The window holds `goOn`'s start, which says nothing of its own, and not kilod's before it.
    let tail = lines.drop { !$0.contains(Transcript.goOn) } + [kilo("a9", "said")]
    let cut = try Cut(lines + [kilo("a9", "said")], bytes: tail.joined(separator: "\n").utf8.count + 50)
    #expect(!String(decoding: cut.page.data, as: UTF8.self).contains("\"k1\""))
    #expect(String(decoding: cut.page.data, as: UTF8.self).contains(Transcript.goOn))
    #expect(cut.head?.quiet == true)
    #expect(cut.history(head: cut.head).map(\.text) == ["said"])
}

@Test func aPageThatBeginsWithATurnNeedsNoReadBack() throws {
    let last = [person("p2", "and now"), kilo("a8", "this")]
    let cut = try Cut([person("p1", "hi")] + quietTurn(tools: 12) + last, bytes: last.joined(separator: "\n").utf8.count + 50)
    #expect(!Transcript.beginsInTurn(cut.page.data, since: ""))
    #expect(Transcript.quietHead(of: [cut.file], before: cut.page.base, since: "", page: cut.page.data) == nil)
}

@Test func aQuietTurnFromBeforeEveryTextShowedStaysMarkedOnALaterPage() throws {
    let old = #"{"type":"user","uuid":"k0","timestamp":"2026-12-09T10:00:00.000Z","promptId":"k0","turnPromptId":"k0","turnOrigin":"peer","isMeta":true,"message":{"role":"user","content":"Another Claude session sent a message"}}"#
    var lines = [person("p1", "hi"), old]
    for i in 0..<12 { lines += [tool("t\(i)"), result("r\(i)", turn: "k0")] }
    let cut = try Cut(lines + [kilo("a1", "note to self"), kilo("a2", "@Loki the parcel is in")])
    let head = try #require(Transcript.quietHead(before: cut.page.base, since: "", open: "2026-12-10T00:00:00.000Z") {
        Transcript.chunk(of: [cut.file], before: $0, bytes: cut.bytes)
    })
    #expect(head == Transcript.QuietHead(quiet: true, old: true))
    let rows = Transcript.history(jsonl: cut.page.data, base: cut.page.base, quiet: "", open: "2026-12-10T00:00:00.000Z",
                                  head: head).messages
    #expect(rows.map(\.text) == ["the parcel is in"])
}
