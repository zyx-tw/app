import Foundation
import Testing
import ZyxKit
@testable import Desk

// #357: a reply to one message on the Mac, as the portal's chat has it. These check what the Mac sends and shows,
// with no window and no connection.

@MainActor private func taken(_ uuid: String, _ text: String) -> String {
    let record: [String: Any] = ["type": "user", "isReplay": true, "uuid": uuid, "message": ["role": "user", "content": text]]
    return String(decoding: try! JSONSerialization.data(withJSONObject: record), as: UTF8.self)
}

@MainActor @Suite struct DeskReplyTests {
    private func session() -> Session {
        let session = Session("00000000-0000-4000-8000-0000000000bb")
        session.restore([
            RemoteMessage(id: "m0", role: .user, text: "部署了嗎"),
            RemoteMessage(id: "m1", role: .assistant, text: "部署好了，**對照圖**在 dev.zyx.tw。"),
            RemoteMessage(id: "m2", role: .user, text: "好"),
        ])
        return session
    }

    @Test func aReplyShowsItsQuoteAboveTheWordsAndTheBarLetsGo() throws {
        let session = session()
        let kilo = try #require(session.rows.first { $0.kind == .claude })
        session.reply(to: kilo)
        #expect(session.replying == Quote(author: .kilo, text: "部署好了，對照圖在 dev.zyx.tw。"))
        session.send("哪一張是新的")
        #expect(session.replying == nil)
        let mine = try #require(session.outbox.first)
        #expect(mine.text == "哪一張是新的")
        #expect(mine.quote?.text == "部署好了，對照圖在 dev.zyx.tw。")
        // kilod hands back what Claude Code took: the words with the tag, shown as the same bubble with its quote.
        session.hear(taken(mine.uuid, Quote.wrap("哪一張是新的", mine.quote)))
        let row = try #require(session.rows.first { $0.uuid == mine.uuid })
        #expect(row.text == "哪一張是新的" && row.quote == mine.quote)
    }

    @Test func aCommandGoesWithoutTheQuoteAndLeavesTheReplyForTheWords() {
        let session = session()
        session.reply(to: session.rows[1])
        session.send("/model")
        #expect(session.replying != nil)
        #expect(session.rows.last?.text == "/model" && session.rows.last?.quote == nil)
    }

    @Test func aReplySentFromThePhoneShowsItsQuote() throws {
        let session = session()
        session.hear(taken("22222222-2222-4222-8222-222222222222",
                           Quote.wrap("那就這樣", Quote(author: .person, text: "部署了嗎"))))
        let row = try #require(session.rows.last)
        #expect(row.kind == .you && row.text == "那就這樣" && row.quote?.author == .person)
    }

    @Test func aReplyReadBackCarriesItsQuoteAndAClickFlashesTheMessage() throws {
        let session = session()
        var reply = RemoteMessage(id: "m3", role: .user, text: "收到")
        reply.quote = Quote(author: .kilo, text: "部署好了，對照圖在 dev.zyx.tw。")
        session.restore(session.rows.isEmpty ? [] : [
            RemoteMessage(id: "m0", role: .user, text: "部署了嗎"),
            RemoteMessage(id: "m1", role: .assistant, text: "部署好了，**對照圖**在 dev.zyx.tw。"),
            RemoteMessage(id: "m2", role: .user, text: "好"),
            reply,
        ])
        let row = try #require(session.rows.last)
        #expect(row.quote == reply.quote)
        session.go(to: try #require(row.quote), from: row.id)
        #expect(session.flashed == session.rows.first { $0.kind == .claude }?.id)
    }
}
