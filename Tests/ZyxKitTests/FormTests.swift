import Foundation
import Testing
@testable import ZyxKit

@Test func aFormIsAnsweredOnItsOwnRoute() {
    let id = "9B2F1BB6-4B6F-4A35-9C67-B368B1CC8E83"
    #expect(RemoteRoute(method: "POST", path: "/sessions/\(id)/answer") == .answer(id))
    #expect(RemoteRoute(method: "GET", path: "/sessions/\(id)/answer") == nil)
    #expect(RemoteRoute(method: "POST", path: "/sessions/nope/answer") == nil)
}

@Test func anAnswerFitsOnlyItsForm() {
    let form = RemoteForm(questions: [
        .init(question: "哪個？", options: [.init(label: "A"), .init(label: "B")]),
        .init(question: "幾個？", options: [.init(label: "1"), .init(label: "2")], multiSelect: true),
    ])
    #expect(RemoteAnswer(seen: "m", answers: ["A", RemoteForm.joined(["1", "2"])]).fits(form))
    #expect(RemoteAnswer(seen: "m", answers: ["要 C", "1"]).fits(form))
    #expect(!RemoteAnswer(seen: "m", answers: ["A"]).fits(form))
    #expect(!RemoteAnswer(seen: "m", answers: ["A", "  "]).fits(form))
    #expect(!RemoteAnswer(seen: "m", answers: ["A", String(repeating: "字", count: RemoteAnswer.longest + 1)]).fits(form))
    #expect(RemoteForm.joined(["1", "2"]) == "1, 2")
}

@Test func anAnsweredFormStaysAsACardOnKilosSide() {
    let lines = [
        #"{"type":"assistant","uuid":"a","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"AskUserQuestion","input":{"questions":[{"question":"放哪個版本？","header":"版本","multiSelect":false,"options":[{"label":"新版","description":""},{"label":"對照","description":""}]}]}}]}}"#,
        #"{"type":"user","uuid":"b","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Your questions have been answered"}]},"timestamp":"2026-12-07T08:05:00.000Z","toolUseResult":{"questions":[{"question":"放哪個版本？","header":"版本","multiSelect":false,"options":[]}],"answers":{"放哪個版本？":"新版"}}}"#,
        #"{"type":"user","uuid":"c","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"ok"}]},"toolUseResult":{"stdout":"ok"}}"#,
    ]
    let messages = Transcript.messages(jsonl: Data(lines.joined(separator: "\n").utf8))
    #expect(messages.filter { $0.role != .tool } == [RemoteMessage(id: "b.0", role: .assistant, text: """
        ```kilo
        {"icon":"check","subtitle":"新版","title":"版本","type":"card","value":"16:05"}
        ```
        """, at: 1796630700000)])
}

@Test func aSecretFormTakesOneValuePerFieldAndShowsOnlyNames() {
    let form = RemoteForm(secret: "wiki", fields: ["帳號", "密碼"])
    #expect(RemoteAnswer(seen: "m", answers: ["loki", " p@ss word "]).fits(form))
    #expect(!RemoteAnswer(seen: "m", answers: ["loki"]).fits(form))
    #expect(!RemoteAnswer(seen: "m", answers: ["loki", String(repeating: "x", count: RemoteAnswer.longestSecret + 1)]).fits(form))
    let line = #"{"type":"user","uuid":"s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t3","content":"已儲存 kilo/wiki-user、kilo/wiki-pass"}]},"toolUseResult":{"stdout":"已儲存 kilo/wiki-user、kilo/wiki-pass\n","stderr":""}}"#
    #expect(Transcript.messages(jsonl: Data(line.utf8)) == [RemoteMessage(id: "s.0", role: .assistant, text: """
        ```kilo
        {"icon":"key","subtitle":"kilo/wiki-user、kilo/wiki-pass","title":"已存","type":"card"}
        ```
        """)])
}
