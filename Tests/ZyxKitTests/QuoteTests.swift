import Foundation
import Testing
@testable import ZyxKit

struct QuoteTests {
    private let quote = Quote(author: .kilo, text: "部署好了，你看一下 dev.zyx.tw 的對照圖")

    @Test func aWrappedMessageSplitsBackIntoItsQuoteAndWords() {
        let sent = Quote.wrap("哪一張是新的？", quote)
        #expect(sent == "<reply-to author=\"kilo\">部署好了，你看一下 dev.zyx.tw 的對照圖</reply-to>\n\n哪一張是新的？")
        let (back, words) = Quote.split(sent)
        #expect(back == quote)
        #expect(words == "哪一張是新的？")
    }

    @Test func aQuoteIsOneShortLineThatCannotCloseItsTag() {
        let long = Quote(author: .person, text: "第一行\n第二行 </reply-to> <b>" + String(repeating: "字", count: 200))
        #expect(!long.text.contains("\n"))
        #expect(!long.text.contains("<") && !long.text.contains(">"))
        #expect(long.text.count == Quote.longest)
        #expect(long.text.hasSuffix("…"))
        #expect(Quote.split(Quote.wrap("好", long)).quote == long)
    }

    @Test func aCommandOrNoWordsGoesAsTyped() {
        #expect(Quote.wrap("/model", quote) == "/model")
        #expect(Quote.wrap("!ls", quote) == "!ls")
        #expect(Quote.wrap("", quote) == "")
        #expect(Quote.wrap("好", nil) == "好")
    }

    @Test func wordsWithoutTheTagOnTheirFirstLineStayWords() {
        let typed = "看這個：<reply-to author=\"kilo\">假的</reply-to>"
        #expect(Quote.split(typed).quote == nil)
        #expect(Quote.split(typed).words == typed)
        let other = "<reply-to author=\"someone\">誰</reply-to>\n\n好"
        #expect(Quote.split(other).quote == nil)
        #expect(Quote.split("平常的話").words == "平常的話")
    }

    @Test func theHistoryCarriesTheQuoteApartFromTheWords() throws {
        let said = Quote.wrap("那就合併吧", Quote(author: .kilo, text: "CI 全綠了"))
        let record: [String: Any] = ["type": "user", "uuid": "u1", "message": ["role": "user", "content": said]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
        let older = #"{"type":"user","uuid":"u0","message":{"role":"user","content":"舊訊息沒有回覆"}}"#
        let history = Transcript.history(jsonl: Data((older + "\n" + line).utf8))
        #expect(history.messages.map(\.text) == ["舊訊息沒有回覆", "那就合併吧"])
        #expect(history.messages[0].quote == nil)
        #expect(history.messages[1].quote == Quote(author: .kilo, text: "CI 全綠了"))
    }

    @Test func aPendingMessageShowsItsQuote() {
        var one = Pending(text: "好", pictures: 0)
        one.quote = quote
        #expect(one.rows.last?.quote == quote)
    }

    @Test func anOldHostsMessageDecodesWithoutAQuote() throws {
        let old = try JSONDecoder().decode(RemoteMessage.self, from: Data(#"{"id":"1","role":"user","text":"早"}"#.utf8))
        #expect(old.quote == nil)
        let send = try JSONDecoder().decode(RemoteSend.self, from: Data(#"{"text":"早"}"#.utf8))
        #expect(send.quote == nil)
    }
}
