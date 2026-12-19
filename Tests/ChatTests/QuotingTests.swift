import Testing
import ZyxKit
@testable import Chat

@MainActor
struct QuotingTests {
    @Test func aLongMessageGoesByItsStartWithoutMarkdown() {
        let text = "## 結果\n\n**全綠了**，" + String(repeating: "很長的說明", count: 40)
        let quote = Quoting.quote(text, fromKilo: true)
        #expect(quote?.author == .kilo)
        #expect(quote?.text.hasPrefix("結果 全綠了，很長的說明") == true)
        #expect(quote?.text.count == Quote.longest)
    }

    @Test func aCardGoesByItsTitleAndAFormByItsFirstAnswer() {
        let card = "```kilo\n{\"type\": \"link\", \"url\": \"https://dev.zyx.tw/x\", \"title\": \"對照圖\"}\n```"
        #expect(Quoting.quote(card, fromKilo: true)?.text == "對照圖")
        let answers = "```kilo\n{\"type\": \"answers\", \"items\": [{\"title\": \"顏色\", \"answer\": \"藍\"}]}\n```"
        #expect(Quoting.quote(answers, fromKilo: true)?.text == "顏色：藍")
        #expect(Quoting.quote("先看這個\n\n" + card, fromKilo: true)?.text == "先看這個")
    }

    @Test func aPictureIsAPhotoAndItsMarkAWord() {
        #expect(Quoting.quote("", fromKilo: false, picture: true)?.text == "照片")
        #expect(Quoting.quote("[image 1] 這張", fromKilo: false)?.text == "圖片 這張")
        #expect(Quoting.quote("   ", fromKilo: false) == nil)
    }

    @Test func aQuoteNamesItsOwnMessageOnly() {
        let text = "部署好了，" + String(repeating: "細節", count: 60)
        let quote = Quoting.quote(text, fromKilo: true)!
        #expect(Quoting.names(quote, text: text, fromKilo: true))
        #expect(!Quoting.names(quote, text: text, fromKilo: false))
        #expect(!Quoting.names(quote, text: "別的訊息", fromKilo: true))
    }
}
