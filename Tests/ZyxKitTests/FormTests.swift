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

@Test func askUserQuestionsInputIsTheFormBothClientsAnswer() throws {
    let input = try JSONSerialization.jsonObject(with: Data(#"{"questions":[{"question":"哪個？","header":"版本","multiSelect":false,"options":[{"label":"A","description":"新的"},{"label":"B"}]},{"question":"幾個？","multiSelect":true,"options":[{"label":"1"},{"label":"2"}]}]}"#.utf8)) as! [String: Any]
    let form = try #require(RemoteForm(asking: input["questions"] as! [[String: Any]]))
    #expect(form.questions.map(\.question) == ["哪個？", "幾個？"])
    #expect(form.questions[0].options == [.init(label: "A", description: "新的"), .init(label: "B")])
    #expect(form.questions[1].multiSelect)
    #expect(RemoteForm(asking: []) == nil)
    // The options in their order, then words of the person's own; each answer by its question's text.
    #expect(RemoteForm.answer(form.questions[1], picked: ["2", "1"], own: "  三 ") == "1, 2, 三")
    #expect(RemoteForm.answer(form.questions[0], picked: [], own: "") == "")
    #expect(form.answered(["A", " 1, 2 "]) == ["哪個？": "A", "幾個？": "1, 2"])
}

@Test func aStreamJSONValueReadsAsJSONSerializationDoes() throws {
    let json = try JSONDecoder().decode(JSON.self, from: Data(#"{"questions":[{"question":"q","multiSelect":true,"options":[{"label":"A"}]}]}"#.utf8))
    let questions = try #require(json["questions"]?.any as? [[String: Any]])
    #expect(RemoteForm(asking: questions)?.questions.first?.multiSelect == true)
}
