import SwiftUI
import ZyxUI

/// Kilo's words with `kilo` blocks in them (the page format, registry/zyx/page in zyx-tw/ui), on the Mac and the
/// iPhone: the words between the blocks stay bubbles, and each block is a card as wide as the conversation, drawn by
/// ZyxUI. A block neither knows shows its JSON in a code box, so nothing Kilo wrote is lost. The markdown inside a
/// card is the app's own (`pageMarkdown`, set once at the top of each app).
public struct RichReply<Words: View>: View {
    let blocks: [Block]
    let words: (String) -> Words

    public init(blocks: [Block], @ViewBuilder words: @escaping (String) -> Words) {
        self.blocks = blocks
        self.words = words
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if case .text(let md) = block {
                    words(md)
                } else if case .unknown(let json) = block, let answers = FormAnswers(json) {
                    // A form the person answered: one card, a row per question.
                    FormAnswersCard(answers: answers)
                        .frame(maxWidth: ChatMetrics.bubble, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    // A card is as wide as a bubble at most, on Kilo's side (`ChatMetrics.bubble`).
                    BlockView(block)
                        .frame(maxWidth: ChatMetrics.bubble, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The blocks of a reply that holds a `kilo` block; nil for plain words, which stay one bubble.
public enum Reply {
    public static func blocks(_ text: String) -> [Block]? {
        guard text.contains("```kilo") else { return nil }
        let blocks = Page.reply(text).blocks
        return blocks.contains { if case .text = $0 { false } else { true } } ? blocks : nil
    }
}
