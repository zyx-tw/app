import Foundation
import Testing
@testable import ZyxKit

private let before = [
    RemoteMessage(id: "u1", role: .user, text: "早安"),
    RemoteMessage(id: "a1", role: .assistant, text: "早"),
]

@Test func aSentMessageShowsUntilTheConversationHoldsIt() {
    let one = Pending(id: "p", text: "幫我看一下", pictures: 1, before: Pending.theirs(before))
    // kilod took it and the turn works, but the transcript does not hold it yet: it is still shown, after the rest.
    #expect(Pending.waiting([one], in: before) == [one])
    #expect(one.rows.map(\.id) == ["p.p0", "p"])
    #expect(one.rows.allSatisfy { $0.role == .user })
    // The transcript holds it, its picture and its words as one message: it is no longer shown twice.
    let held = before + [RemoteMessage(id: "u2.0", role: .user, text: "", image: true),
                         RemoteMessage(id: "u2.1", role: .user, text: "幫我看一下"),
                         RemoteMessage(id: "t", role: .tool, text: "Read")]
    #expect(Pending.waiting([one], in: held).isEmpty)
}

@Test func twoSentMessagesAreHeldInOrder() {
    let first = Pending(id: "p1", text: "一", pictures: 0, state: .sent, before: Pending.theirs(before))
    let second = Pending(id: "p2", text: "二", pictures: 0, before: Pending.theirs(before))
    let one = before + [RemoteMessage(id: "u2", role: .user, text: "一"), RemoteMessage(id: "a2", role: .assistant, text: "嗯")]
    #expect(Pending.waiting([first, second], in: one) == [second])
    let both = one + [RemoteMessage(id: "u3", role: .user, text: "二")]
    #expect(Pending.waiting([first, second], in: both).isEmpty)
}

@Test func aFailedMessageStaysUntilSentAgain() {
    let failed = Pending(id: "p", text: "一", pictures: 0, state: .failed, before: Pending.theirs(before))
    let other = before + [RemoteMessage(id: "u2", role: .user, text: "別的")]
    #expect(Pending.waiting([failed], in: other) == [failed])
}

@Test func aSecondMessageAfterTheFirstWasHeldIsHeldToo() {
    let first = Pending(id: "p1", text: "照片", pictures: 1, state: .sent, before: Pending.theirs(before))
    let afterFirst = before + [RemoteMessage(id: "4.9.s0p0", role: .user, text: "", image: true),
                               RemoteMessage(id: "sent0", role: .user, text: "照片"),
                               RemoteMessage(id: "sent0.1", role: .assistant, text: "收到。")]
    let second = Pending(id: "p2", text: "好了沒", pictures: 0, state: .sent, before: Pending.theirs(afterFirst))
    #expect(Pending.waiting([first, second], in: afterFirst) == [second])
    let both = afterFirst + [RemoteMessage(id: "sent1", role: .user, text: "好了沒")]
    #expect(Pending.waiting([first, second], in: both).isEmpty)
}

@Test func aHeldMessageNamesTheRowsOfItsPictures() {
    let one = Pending(id: "p", text: "看", pictures: 2, before: Pending.theirs(before))
    #expect(one.held(in: before).isEmpty)
    let held = before + [RemoteMessage(id: "u2.0", role: .user, text: "", image: true),
                         RemoteMessage(id: "u2.1", role: .user, text: "", image: true),
                         RemoteMessage(id: "u2.2", role: .user, text: "看")]
    #expect(one.held(in: held) == ["u2.0", "u2.1"])
}
