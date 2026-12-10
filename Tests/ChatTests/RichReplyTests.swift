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
