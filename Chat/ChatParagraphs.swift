import SwiftUI

/// The person's words in a bubble, a paragraph at a time: a blank line becomes `ChatMetrics.blockGap`, as between
/// Kilo's blocks, not a whole empty line. Lines of one paragraph stay together.
public struct ChatParagraphs<Paragraph: View>: View {
    let paragraphs: [String]
    let gap: CGFloat
    let paragraph: (String) -> Paragraph

    public init(_ text: String, gap: CGFloat, @ViewBuilder paragraph: @escaping (String) -> Paragraph) {
        self.paragraphs = Self.split(text)
        self.gap = gap
        self.paragraph = paragraph
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: gap) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, words in paragraph(words) }
        }
    }

    /// The paragraphs of `text`: split at each blank line (one or more, spaces alone count as blank), with no empty
    /// one at either end. Text with no blank line is one paragraph, as it was.
    public static func split(_ text: String) -> [String] {
        var paragraphs: [String] = []
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !lines.isEmpty { paragraphs.append(lines.joined(separator: "\n")); lines = [] }
            } else {
                lines.append(line)
            }
        }
        if !lines.isEmpty { paragraphs.append(lines.joined(separator: "\n")) }
        return paragraphs.isEmpty ? [text] : paragraphs
    }
}
