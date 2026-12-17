import AppKit
import SwiftUI
import Testing
import ZyxUI
@testable import Chat

/// The words of a reply with a link, a card and stats, as Kilo writes them.
let reply = """
    看這裡：
    ```kilo
    {"type": "link", "url": "https://dev.zyx.tw/kilo-sidebar-layer-1210", "title": "對照圖"}
    ```
    ```kilo
    {"type": "card", "title": "側欄改版", "subtitle": "已合併"}
    ```
    ```kilo
    {"type": "stats", "items": [{"label": "PR", "value": "3"}]}
    ```
    """

@Test func aReplyWithBlocksIsCardsNotJSON() throws {
    let blocks = try #require(Reply.blocks(reply))
    let kinds = blocks.map { block -> String in
        switch block {
        case .text: "text"
        case .link: "link"
        case .card: "card"
        case .stats: "stats"
        default: "other"
        }
    }
    #expect(kinds == ["text", "link", "card", "stats"])
}

@Test func wordsAloneStayOneBubble() {
    #expect(Reply.blocks("CI 綠了會直接合併。") == nil)
}

@Test func aBlockThatIsNotJSONIsShownAsCode() {
    // Not JSON: the reply is words alone, a code fence among them, one bubble as before.
    let text = "壞的：\n```kilo\n{\"type\": \"link\", \n```"
    #expect(Reply.blocks(text) == nil)
    #expect(Page.reply(text).blocks.contains { if case .text(let md) = $0 { md.contains("```json") } else { false } })
}

/// Drawn on the Mac, the cards take the room a card takes, far more than one line of code each.
@MainActor @Test func theMacDrawsTheCards() throws {
    let blocks = try #require(Reply.blocks(reply))
    let view = RichReply(blocks: blocks) { Text($0) }.frame(width: 600)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try #require(renderer.nsImage)
    #expect(image.size.width == 600)
    #expect(image.size.height > 150)
    if let out = ProcessInfo.processInfo.environment["CHAT_SNAPSHOT"],
       let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
       let png = rep.representation(using: .png, properties: [:]) {
        try png.write(to: URL(fileURLWithPath: out))
    }
}

// Issue #336: the addresses inside a kilo block are the block's own. The page cards under Kilo's words and the
// words they take out never touch a block, so a link block stays whole, its one card with its own title.

private func link(_ url: String, _ title: String) -> String {
    "```kilo\n{\"type\":\"link\",\"url\":\"\(url)\",\"title\":\"\(title)\"}\n```"
}

private func linkBlock(_ text: String) -> (url: String, title: String?)? {
    for block in Reply.blocks(text) ?? [] { if case .link(let url, let title, _) = block { return (url, title) } }
    return nil
}

@Test func aLinkBlockWhoseTitleStartsWithLatinLettersStaysWhole() throws {
    let text = "盤點好了。\n" + link("https://dev.zyx.tw/carrel-console-audit-1217", "Carrel 後台對照大廠的盤點")
    #expect(Reply.pageCards(text).isEmpty)
    let shown = Reply.withoutPages(text)
    #expect(shown == text)
    let block = try #require(linkBlock(shown))
    #expect(block.url == "https://dev.zyx.tw/carrel-console-audit-1217")
    #expect(block.title == "Carrel 後台對照大廠的盤點")
}

@Test func aLinkBlockWhoseTitleIsCJKStaysWhole() throws {
    let text = link("https://dev.zyx.tw/router-compare-1207", "路由器比較")
    #expect(Reply.pageCards(text).isEmpty)
    #expect(Reply.withoutPages(text) == text)
    #expect(try #require(linkBlock(text)).title == "路由器比較")
}

@Test func aCardsHrefStaysOnTheCard() throws {
    let text = "```kilo\n{\"type\":\"card\",\"title\":\"Daily\",\"href\":\"https://dev.zyx.tw/daily-1217\"}\n```"
    #expect(Reply.pageCards(text).isEmpty)
    #expect(Reply.withoutPages(text) == text)
    let blocks = try #require(Reply.blocks(text))
    #expect(blocks.contains { if case .card(_, _, _, _, _, let href) = $0 { href == "https://dev.zyx.tw/daily-1217" } else { false } })
}

@Test func aBareAddressBesideABlockIsACardAndTheBlockStays() throws {
    let block = link("https://dev.zyx.tw/carrel-console-audit-1217", "Carrel 後台對照大廠的盤點")
    let text = "另一頁：https://dev.zyx.tw/other-page-1217\n" + block
    #expect(Reply.pageCards(text) == ["other-page-1217"])
    #expect(Reply.withoutPages(text) == "另一頁\n" + block)
    #expect(try #require(linkBlock(Reply.withoutPages(text))).title == "Carrel 後台對照大廠的盤點")
}

@Test func aPageInTheWordsAndInALinkBlockIsOneCard() {
    let url = "https://dev.zyx.tw/carrel-console-audit-1217"
    let text = "看這裡：\(url)\n" + link(url, "Carrel 後台對照大廠的盤點")
    // The link block is the page's card; the words lose the address all the same.
    #expect(Reply.pageCards(text).isEmpty)
    #expect(Reply.withoutPages(text) == "看這裡\n" + link(url, "Carrel 後台對照大廠的盤點"))
}

@Test func imagesAndSourcesKeepTheirAddresses() {
    let text = """
        ```kilo
        {"type":"images","items":[{"src":"https://dev.zyx.tw/shot-1217"}]}
        ```
        ```kilo
        {"type":"sources","items":[{"label":"Plan","url":"https://dev.zyx.tw/plan-1217"}]}
        ```
        """
    #expect(Reply.pageCards(text).isEmpty)
    #expect(Reply.withoutPages(text) == text)
}

@Test func wordsWithoutBlocksStillLoseTheirPage() {
    #expect(Reply.pageCards("整理成一頁了：https://dev.zyx.tw/dev-switch-1207") == ["dev-switch-1207"])
    #expect(Reply.withoutPages("整理成一頁了：https://dev.zyx.tw/dev-switch-1207") == "整理成一頁了")
    #expect(Reply.withoutPages("看 [這頁](https://dev.zyx.tw/dev-switch-1207)") == "看 這頁")
}
