import Foundation
import Testing
import ZyxKit
@testable import Desk

// 12-16, the owner: on the Mac a photo of the evening before sat between the breakfast just sent and Kilo's reply to
// it, while the iPhone showed the same conversation right (#302). The photo's row and the new turn's steps had the
// same id in the list. These check the conversation's order with no window and no connection.

@MainActor private func taken(_ uuid: String, _ text: String) -> String {
    #"{"type":"user","isReplay":true,"uuid":"\#(uuid)","message":{"role":"user","content":"\#(text)"}}"#
}
@MainActor private func said(_ text: String) -> String {
    #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(text)"}]}}"#
}
private let ran = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"Bash","input":{"command":"ls"}}]}}"#

@MainActor @Suite struct OrderTests {
    private func session() -> Session { Session("00000000-0000-4000-8000-0000000000aa") }
    private func texts(_ session: Session) -> [String] { session.shown.filter { $0.kind != .tool }.map(\.text) }

    @Test func noTwoItemsOfALongConversationShareAnId() {
        // 400 rows read back, then a window open long enough for over 1,000 live rows.
        let session = session()
        session.restore((0..<400).map { RemoteMessage(id: "m\($0)", role: $0 % 2 == 0 ? .user : .assistant, text: "Old \($0)") })
        for i in 0..<1500 { session.append(i % 3 == 0 ? .tool : i % 3 == 1 ? .claude : .you, "Live \(i)") }
        let ids = Item.group(session.shown).map(\.id)
        #expect(Set(ids).count == ids.count, "\(ids.count - Set(ids).count) items share an id")
    }

    @Test func readAgainTheSameMessageKeepsItsNumber() {
        // The window of rows moves as the conversation grows: a message keeps its number, whatever its place.
        let session = session()
        let all = (0..<10).map { RemoteMessage(id: "m\($0)", role: .assistant, text: "\($0)") }
        session.restore(Array(all.prefix(6)))
        let before = Dictionary(uniqueKeysWithValues: session.rows.map { ($0.text, $0.id) })
        session.restore(Array(all.suffix(7)))
        for row in session.rows { if let id = before[row.text] { #expect(row.id == id) } }
        #expect(Set(session.rows.map(\.id)).count == 7)
    }

    @Test func aReplyThatComesWhileASendWaitsIsAboveIt() throws {
        let session = session()
        session.hear(taken("11111111-1111-4111-8111-111111111111", "breakfast"))
        session.send("a photo")
        let mine = try #require(session.outbox.first)
        session.hear(ran)
        session.hear(said("Breakfast is logged."))
        #expect(texts(session) == ["breakfast", "Breakfast is logged.", "a photo"])
        // kilod has it: it takes kilod's place, the same bubble, once.
        session.hear(taken(mine.uuid, "a photo"))
        session.hear(said("Nice."))
        #expect(texts(session) == ["breakfast", "Breakfast is logged.", "a photo", "Nice."])
        #expect(session.outbox.isEmpty)
        #expect(session.rows.first { $0.uuid == mine.uuid }?.id == mine.id)
    }

    @Test func oneThatDidNotGoSaysSoAndGoesAgainUnderItsId() throws {
        let session = session()
        session.send("hello")
        let mine = try #require(session.outbox.first)
        session.hear(#"{"type":"system","subtype":"kilo_unsent","uuid":"\#(mine.uuid)"}"#)
        #expect(session.outbox.first?.failed == true)
        session.retry(mine)
        #expect(session.outbox.map(\.uuid) == [mine.uuid] && session.outbox.first?.failed == false)
        session.hear(taken(mine.uuid, "hello"))
        #expect(session.outbox.isEmpty && texts(session) == ["hello"])
    }

    @Test func oneTypedAndNeverSeenGoesAgainUnderANewId() throws {
        let session = session()
        session.send("hello")
        let mine = try #require(session.outbox.first)
        session.hear(#"{"type":"system","subtype":"kilo_unconfirmed","uuid":"\#(mine.uuid)"}"#)
        session.retry(try #require(session.outbox.first))
        #expect(session.outbox.count == 1 && session.outbox.first?.uuid != mine.uuid)
        session.drop(try #require(session.outbox.first))
        #expect(session.shown.isEmpty)
    }

    @Test func oneNothingIsHeardOfSaysSo() async throws {
        let session = session()
        session.patience = .milliseconds(50)
        session.send("hello")
        for _ in 0..<100 where session.outbox.first?.failed != true { try await Task.sleep(for: .milliseconds(20)) }
        #expect(session.outbox.first?.failed == true)
    }

    @Test func aCommandIsARowAtOnceUnlessItDidNotGo() throws {
        let session = session()
        session.send("/compact")
        #expect(session.outbox.isEmpty && texts(session) == ["/compact"])
    }
}
