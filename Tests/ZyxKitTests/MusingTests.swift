import Foundation
import Testing
@testable import ZyxKit

private func said(_ text: String, image: Bool = false) -> RemoteMessage {
    RemoteMessage(id: UUID().uuidString, role: .user, text: text, image: image ? true : nil)
}

@Test func beforeAToolTheWordsFollowThePersonsMessage() {
    #expect(Musing.of([said("好了沒")]) == .hurry)
    #expect(Musing.of([said("這張怎麼了"), said("", image: true)]) == .picture)
    #expect(Musing.of([said("為什麼 CI 會掛")]) == .question)
    #expect(Musing.of([said("幫我把按鈕改成藍色")]) == .task)
    #expect(Musing.of([said("嗯")]) == .thinking)
}

@Test func atAToolTheWordsFollowTheTool() {
    let start = [said("幫我看一下")]
    #expect(Musing.of(start + [RemoteMessage(id: "t", role: .tool, text: "Read: /a/README.md")]) == .reading)
    #expect(Musing.of(start + [RemoteMessage(id: "t", role: .tool, text: "Read: /a/shot.PNG")]) == .looking)
    #expect(Musing.of(start + [RemoteMessage(id: "t", role: .tool, text: "WebSearch: x")]) == .web)
    #expect(Musing.of(start + [RemoteMessage(id: "t", role: .tool, text: "SendMessage")]) == .talking)
    #expect(Musing.of(start + [RemoteMessage(id: "t", role: .tool, text: "Monitor: until x")]) == .waiting)
    #expect(Musing.of(start + [RemoteMessage(id: "t", role: .tool, text: "mcp__pw__open: x")]) == .running)
    // Words between tools: the person's message again, until the next tool.
    #expect(Musing.of(start + [RemoteMessage(id: "t", role: .tool, text: "Edit: a"),
                               RemoteMessage(id: "w", role: .assistant, text: "改好了")]) == .task)
    #expect(Musing.hurried(start + [said("快一點")]))
}

@Test func everyWordEndsInZhongAndNamesNoTool() {
    let all: [Musing] = [.thinking, .question, .task, .hurry, .picture, .reading, .searching, .web, .running,
                         .editing, .talking, .looking, .waiting]
    for musing in all {
        #expect(musing.words.count >= 4)
        #expect(Set(musing.words).count == musing.words.count)
        for word in musing.words {
            #expect(word.hasSuffix("中"))
            #expect(!word.contains { $0.isASCII })
        }
    }
}
