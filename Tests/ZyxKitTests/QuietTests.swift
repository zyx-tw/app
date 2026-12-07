import Foundation
import Testing
@testable import ZyxKit

/// A transcript of the home conversation, one record a line.
private func jsonl(_ lines: [String]) -> Data { Data(lines.joined(separator: "\n").utf8) }

private func person(_ uuid: String, _ text: String) -> String {
    #"{"type":"user","uuid":"\#(uuid)","promptId":"\#(uuid)","turnPromptId":"\#(uuid)","turnOrigin":"sdk","message":{"role":"user","content":"\#(text)"}}"#
}

private func kilo(_ uuid: String, _ text: String) -> String {
    #"{"type":"assistant","uuid":"\#(uuid)","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
}

private func tool(_ uuid: String) -> String {
    #"{"type":"assistant","uuid":"\#(uuid)","message":{"role":"assistant","content":[{"type":"tool_use","id":"x","name":"Bash","input":{"command":"ls"}}]}}"#
}

private let foreman = Transcript.internal("tab x stopped", from: "foreman")
    .replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")

@Test func aTurnKilodBeganShowsNothingUnlessMarked() {
    let lines = [
        person("p1", "hi"), kilo("a1", "hello"),
        person("k1", foreman), tool("a2"), kilo("a3", "nothing for Loki"),
    ]
    let history = Transcript.history(jsonl: jsonl(lines), quiet: "")
    #expect(history.messages.map(\.text) == ["hi", "hello"])
    #expect(Transcript.endsQuiet(jsonl: jsonl(lines)))
    // The same conversation, outside home, shows it all but kilod's own message.
    #expect(Transcript.history(jsonl: jsonl(lines)).messages.map(\.text).contains("nothing for Loki"))
}

@Test func aMarkedTextShowsWithoutTheMark() {
    let lines = [person("k1", foreman), tool("a1"), kilo("a2", "@Loki tab x is done, PR merged")]
    #expect(Transcript.history(jsonl: jsonl(lines), quiet: "").messages.map(\.text) == ["tab x is done, PR merged"])
    #expect(Transcript.forPerson("@Loki：好了") == "好了")
    #expect(Transcript.forPerson("@Lokix hi") == nil)
    #expect(Transcript.forPerson("沒事") == nil)
}

@Test func turnsClaudeCodeBeganAreQuietToo() {
    let peer = #"{"type":"user","uuid":"m1","promptId":"m1","turnPromptId":"m1","turnOrigin":"peer","isMeta":true,"message":{"role":"user","content":"Another Claude session sent a message"}}"#
    let task = #"{"type":"user","uuid":"t1","promptId":"t1","turnPromptId":"t1","turnOrigin":"task_notification","message":{"role":"user","content":"<task-notification>done</task-notification>"}}"#
    let lines = [peer, kilo("a1", "replied to it"), task, kilo("a2", "read it"), person("p1", "what now"), kilo("a3", "this")]
    #expect(Transcript.history(jsonl: jsonl(lines), quiet: "").messages.map(\.text) == ["what now", "this"])
    #expect(!Transcript.endsQuiet(jsonl: jsonl(lines)))
}

@Test func thePersonSpeakingInTheMiddleOfAQuietTurnMakesTheRestTheirs() {
    let queued = #"{"type":"attachment","uuid":"q1","attachment":{"type":"queued_command","prompt":[{"type":"text","text":"are you there"}]}}"#
    let lines = [person("k1", foreman), kilo("a1", "hidden"), queued, kilo("a2", "yes")]
    #expect(Transcript.history(jsonl: jsonl(lines), quiet: "").messages.map(\.text) == ["yes"])
    #expect(!Transcript.endsQuiet(jsonl: jsonl(lines)))
}

@Test func goingOnUnderAnotherAccountKeepsTheTurnAsItWas() {
    let lines = [person("k1", foreman), kilo("a1", "hidden"), person("g1", Transcript.goOn), kilo("a2", "still hidden")]
    #expect(Transcript.history(jsonl: jsonl(lines), quiet: "").messages.isEmpty)
    let theirs = [person("p1", "hi"), person("g1", Transcript.goOn), kilo("a1", "hello")]
    #expect(Transcript.history(jsonl: jsonl(theirs), quiet: "").messages.last?.text == "hello")
}

@Test func aMessageInTheMiddleOfThePersonsTurnHidesNothing() {
    let peerQueued = #"{"type":"attachment","uuid":"q1","origin":{"kind":"peer"},"attachment":{"type":"queued_command","prompt":"Another Claude session sent a message"}}"#
    let lines = [person("p1", "do it"), tool("a1"), peerQueued, kilo("a2", "done")]
    #expect(Transcript.history(jsonl: jsonl(lines), quiet: "").messages.map(\.role) == [.user, .tool, .assistant])
    #expect(Transcript.history(jsonl: jsonl(lines), quiet: "").messages.last?.text == "done")
}

@Test func whatKiloSaidBeforeTheRuleStaysAsItWas() {
    let old = #"{"type":"user","uuid":"m1","timestamp":"2026-12-06T10:00:00.000Z","promptId":"m1","turnPromptId":"m1","turnOrigin":"peer","isMeta":true,"message":{"role":"user","content":"Another Claude session sent a message"}}"#
    let lines = [old, kilo("a1", "installed on your phone")]
    #expect(Transcript.history(jsonl: jsonl(lines), quiet: "2026-12-06T13:00:00.000Z").messages.map(\.text) == ["installed on your phone"])
    #expect(Transcript.history(jsonl: jsonl(lines), quiet: "2026-12-06T09:00:00.000Z").messages.isEmpty)
}

@Test func wordsClaudeCodeWroteItselfDoNotShow() {
    let synthetic = #"{"type":"assistant","uuid":"s1","isApiErrorMessage":false,"message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"No response requested."}]}}"#
    let failed = #"{"type":"assistant","uuid":"s2","isApiErrorMessage":true,"message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"API Error: 529 overloaded"}]}}"#
    let lines = [person("p1", "hi"), kilo("a1", "hello"), synthetic, person("p2", "again"), failed]
    #expect(Transcript.history(jsonl: jsonl(lines)).messages.map(\.text) == ["hi", "hello", "again", "API Error: 529 overloaded"])
}
