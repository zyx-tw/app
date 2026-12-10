import Foundation
import Testing
@testable import RemoteHost
import ZyxKit

/// The decisions kilod makes from Claude Code's words and requests alone, with no process behind them.
@Suite struct HeadlessTests {
    private func ask(_ tool: String, questions: [[String: Any]] = []) -> Headless.Ask {
        var ask = Headless.Ask(request: "r1", tool: tool, input: ["questions": questions])
        ask.questions = questions
        return ask
    }

    @Test func aTabKeepsTheLastSentenceClaudeWrote() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("naming-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = [
            #"{"type":"user","message":{"role":"user","content":"fix the build"}}"#,
            #"{"type":"assistant","message":{"model":"claude","content":[{"type":"text","text":"Looking.\nThe build is **green**."}]}}"#,
            #"{"type":"assistant","message":{"model":"claude","content":[{"type":"tool_use","name":"Bash","input":{"text":"x"}}]}}"#,
            #"{"type":"assistant","message":{"model":"<synthetic>","content":[{"type":"text","text":"No response requested."}]}}"#,
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        var known = Headless.Naming()
        Headless.naming(url, &known)
        #expect(known.first == "fix the build")
        #expect(known.last == "The build is green.")
    }

    @Test func aLimitIsToldByClaudeCodesOwnWords() {
        #expect(Headless.atLimit("You've hit your 5-hour limit · resets 5am"))
        #expect(Headless.atLimit("You've hit your weekly limit"))
        #expect(!Headless.atLimit("No limit was hit."))
        #expect(!Headless.atLimit("Done."))
    }

    @Test func outOfCreditsIsAnAnswerThatSaysSo() {
        let refused: [String: Any] = ["message": ["content": [["type": "text", "text": "Fable 5.2 requires usage credits. Switch to another model to continue."]]]]
        let answered: [String: Any] = ["message": ["content": [["type": "text", "text": "Here it is."]]]]
        #expect(Headless.outOfCredits(refused))
        #expect(!Headless.outOfCredits(answered))
        #expect(!Headless.outOfCredits(["message": "plain"]))
    }

    @Test func onlyThePersonsQuestionsWaitForThem() {
        #expect(Headless.waitsForPerson(["tool_name": "AskUserQuestion"]))
        #expect(Headless.waitsForPerson(["tool_name": "ExitPlanMode"]))
        #expect(Headless.waitsForPerson(["tool_name": "Bash", "requires_user_interaction": true]))
        #expect(Headless.waitsForPerson(["tool_name": "Bash", "matched_ask_rule": "Bash(rm:*)"]))
        #expect(!Headless.waitsForPerson(["tool_name": "Bash", "matched_ask_rule": NSNull()]))
        #expect(!Headless.waitsForPerson(["tool_name": "Bash"]))
    }

    @Test func aQuestionsNotificationIsItsHeaderAndFirstSentence() {
        let asked = ask("AskUserQuestion", questions: [["header": "部署", "question": "現在部署嗎？還是等明天"]])
        #expect(Headless.asking(asked) == "部署：現在部署嗎？")
        #expect(Headless.asking(ask("AskUserQuestion", questions: [["question": "Ship it? Or wait"]])) == "Ship it?")
        #expect(Headless.asking(ask("AskUserQuestion", questions: [["question": ""]])) == "Kilo 有問題問你")
        #expect(Headless.asking(ask("ExitPlanMode")) == "Kilo 想讓你看計畫")
        #expect(Headless.asking(ask("Bash")) == nil)
    }

    @Test func aSecretIsKeptOnlyUnderAKiloName() {
        #expect(Headless.secretName("github-token") == "kilo/github-token")
        #expect(Headless.secretName("kilo/github-token") == "kilo/github-token")
        #expect(Headless.secretName("kilo/age-recovery") == nil)
        #expect(Headless.secretName("../etc") == nil)
        #expect(Headless.secretName("Upper") == nil)
        #expect(Headless.secretName("") == nil)
    }

    @Test func wordsSentAgainGetANewIDAndKeepTheRest() throws {
        let line = try JSONSerialization.data(withJSONObject: ["type": "user", "uuid": "old", "message": ["content": "hi"]])
        let again = try #require(Headless.again(line))
        let object = try #require(try JSONSerialization.jsonObject(with: again.line) as? [String: Any])
        #expect(object["uuid"] as? String == again.uuid)
        #expect(again.uuid != "old")
        #expect((object["message"] as? [String: Any])?["content"] as? String == "hi")
        #expect(Headless.again(nil) == nil)
        #expect(Headless.again(Data("not json".utf8)) == nil)
    }

    @Test func aQuestionBecomesAFormAndOtherToolsDoNot() throws {
        let asked = ask("AskUserQuestion", questions: [[
            "question": "Which?", "header": "Pick", "multiSelect": true,
            "options": [["label": "A", "description": "first"], ["label": "B"]],
        ]])
        let form = try #require(Headless.form(asked))
        #expect(form == RemoteForm(questions: [RemoteForm.Question(
            question: "Which?", header: "Pick",
            options: [RemoteForm.Option(label: "A", description: "first"), RemoteForm.Option(label: "B", description: nil)],
            multiSelect: true)]))
        #expect(Headless.form(ask("Bash")) == nil)
        #expect(Headless.form(ask("AskUserQuestion")) == nil)
    }

    /// 12-10: kilo-ask-secret from home failed under kilo-tui: tmux's server left its parent for init, so the
    /// tool's process never descended from the run.
    @Test func aSecretIsAskedOnlyFromHomesOwnGroup() {
        let home = "/sys/fs/cgroup/system.slice/kilo.service/run-1357422"
        // Home under tmux: the same cgroup, whatever the ancestry.
        #expect(Headless.within("0::/system.slice/kilo.service/run-1357422\n", group: home))
        #expect(Headless.within("0::/system.slice/kilo.service/run-1357422/inner\n", group: home))
        // A work tab's group, or one whose number only starts the same, is refused.
        #expect(!Headless.within("0::/system.slice/kilo.service/run-2000001\n", group: home))
        #expect(!Headless.within("0::/system.slice/kilo.service/run-13574220\n", group: home))
        #expect(!Headless.within("0::/user.slice/user-1000.slice\n", group: home))
        #expect(!Headless.within("", group: home))
        // Home headless: its own process descends from the run, with no group at all.
        let me = getpid()
        #expect(Headless.belongs(me, to: me, group: nil))
        #expect(!Headless.belongs(me, to: 1_999_999_999, group: nil))
        #expect(!Headless.belongs(me, to: 1_999_999_999, group: home))
    }
}
