import SwiftUI

/// Kilo's words with `kilo` blocks in them (the page format, registry/zyx/page in zyx-tw/ui): the words between
/// the blocks stay bubbles, and each block is a card as wide as the conversation, drawn by ZyxUI. A block this
/// app does not know shows its JSON in a code box, so nothing Kilo wrote is lost.
struct RichReply<Words: View>: View {
    let blocks: [Block]
    @ViewBuilder let words: (String) -> Words

    var body: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if case .text(let md) = block {
                    words(md)
                } else {
                    BlockView(block)
                        .pageMarkdown(MarkdownRenderer { AnyView(MarkdownText(text: $0)) })
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The blocks of words that hold a `kilo` block; nil for plain words, which stay one bubble.
    static func blocks(_ text: String) -> [Block]? {
        guard text.contains("```kilo") else { return nil }
        let blocks = Page.reply(text).blocks
        return blocks.contains { if case .text = $0 { false } else { true } } ? blocks : nil
    }
}
