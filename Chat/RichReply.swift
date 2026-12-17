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

    /// The words of a reply without its `kilo` blocks: what a scan for links reads, so an address inside a block
    /// (a link's url, a card's href) is the block's alone.
    public static func words(_ text: String) -> String {
        parts(text).filter { !$0.block }.map(\.text).joined(separator: "\n")
    }

    /// The reply with `change` run over each run of its words, and each `kilo` block left as Kilo wrote it.
    public static func changingWords(_ text: String, _ change: (String) -> String) -> String {
        guard text.contains("```kilo") else { return change(text) }
        return parts(text).map { $0.block ? $0.text : change($0.text) }.joined(separator: "\n")
    }

    /// The dev.zyx.tw pages a reply links in its words, each once, for a card under them. An address inside a
    /// `kilo` block is the block's: a card's href stays on that card, and a page a link block names is that block's
    /// card alone, so a page is never 2 cards.
    public static func pageCards(_ text: String) -> [String] {
        let linked = Set((blocks(text) ?? []).compactMap { block -> String? in
            guard case .link(let url, _, _) = block, let url = URL(string: url) else { return nil }
            return PageAddress.id(in: url)
        })
        return PageAddress.ids(in: words(text)).filter { !linked.contains($0) }
    }

    /// The reply without the dev.zyx.tw pages its words link, since a card names each: a link written as
    /// `[words](url)` keeps its words, and a bare address goes, with the colon before it. A `kilo` block stays as
    /// Kilo wrote it.
    public static func withoutPages(_ text: String) -> String {
        let ids = PageAddress.ids(in: words(text))
        guard !ids.isEmpty else { return text }
        return changingWords(text) { words in
            var words = words
            for id in ids {
                let page = "https?://dev\\.zyx\\.tw/" + NSRegularExpression.escapedPattern(for: id) + "[^\\s)]*"
                words = words.replacingOccurrences(of: "\\[([^\\]]*)\\]\\(" + page + "\\)", with: "$1", options: .regularExpression)
                words = words.replacingOccurrences(of: "[:：]?[ \\t]*" + page, with: "", options: .regularExpression)
            }
            return words
        }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The reply in runs of lines, each a `kilo` block (its fences too) or words, found as `Page.reply` finds them:
    /// a `kilo` fence opens a block that the next ``` line closes, and other fenced code is words, kept whole.
    static func parts(_ text: String) -> [(block: Bool, text: String)] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var parts: [(block: Bool, lines: [Substring])] = []
        func add(_ line: Substring, block: Bool) {
            if let last = parts.last, last.block == block { parts[parts.count - 1].lines.append(line) }
            else { parts.append((block, [line])) }
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if opensKilo(line) {
                // A block of its own, even right after another one.
                parts.append((true, [line]))
                i += 1
                while i < lines.count {
                    parts[parts.count - 1].lines.append(lines[i])
                    i += 1
                    if closes(lines[i - 1], "`", 3) { break }
                }
                continue
            }
            if let (char, count) = fence(line) {
                add(line, block: false)
                i += 1
                while i < lines.count {
                    add(lines[i], block: false)
                    i += 1
                    if closes(lines[i - 1], char, count) { break }
                }
                continue
            }
            add(line, block: false)
            i += 1
        }
        return parts.map { ($0.block, $0.lines.joined(separator: "\n")) }
    }

    private static func indent(_ line: Substring) -> (Int, Substring) {
        let spaces = line.prefix(while: { $0 == " " }).count
        return (spaces, line.dropFirst(spaces))
    }

    private static func opensKilo(_ line: Substring) -> Bool {
        let (spaces, rest) = indent(line)
        return spaces <= 3 && rest.hasPrefix("```kilo") && rest.dropFirst(7).allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func fence(_ line: Substring) -> (Character, Int)? {
        let (spaces, rest) = indent(line)
        guard spaces <= 3, let first = rest.first, first == "`" || first == "~" else { return nil }
        let count = rest.prefix(while: { $0 == first }).count
        return count >= 3 ? (first, count) : nil
    }

    private static func closes(_ line: Substring, _ char: Character, _ count: Int) -> Bool {
        let (spaces, rest) = indent(line)
        guard spaces <= 3, rest.first == char else { return false }
        let run = rest.prefix(while: { $0 == char })
        return run.count >= count && rest.dropFirst(run.count).allSatisfy { $0 == " " || $0 == "\t" }
    }
}
