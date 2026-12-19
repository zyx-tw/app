import Foundation
import SwiftUI
#if canImport(ZyxKit)
// The iPhone app compiles ZyxKit's files into itself; the Mac takes the module.
import ZyxKit
#endif
import ZyxUI

/// What a reply quotes of a message, the same on the Mac and the iPhone (`Quote`): its start as the conversation
/// shows it, one line. A long message goes by its start, a card by its title, a form's answers by the first, a
/// picture as 照片.
public enum Quoting {
    /// The quote of a message of Kilo's (`fromKilo`) or the person's, as the conversation shows it. Nil when nothing
    /// of it reads as words.
    public static func quote(_ text: String, fromKilo: Bool, picture: Bool = false) -> Quote? {
        let author: Quote.Author = fromKilo ? .kilo : .person
        let line = excerpt(text, fromKilo: fromKilo)
        if line.isEmpty { return picture ? Quote(author: author, text: "照片") : nil }
        return Quote(author: author, text: line)
    }

    /// The words of `quote` for a message. Matches `Quote.text` for the same message, so a quote finds it again.
    public static func excerpt(_ text: String, fromKilo: Bool) -> String {
        var text = text
        if fromKilo {
            text = Reaction.split(text).rest
            if text.contains("```kilo") {
                let words = Quote.line(Markdown.plain(Reply.words(text)))
                if !words.isEmpty { return words }
                return Quote.line(blockTitle(text) ?? "")
            }
        } else {
            // A mark for a picture reads as the word the bubble shows.
            text = text.replacingOccurrences(of: "\\[image \\d+\\]", with: "圖片", options: .regularExpression)
        }
        return Quote.line(Markdown.plain(text))
    }

    /// The first title of a `kilo` block in the words: a card's title, a link's, or a form's first question and answer.
    static func blockTitle(_ text: String) -> String? {
        for match in text.matches(of: /```kilo[ \t]*\n(?<json>[\s\S]*?)\n?```/) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(match.output.json.utf8)) as? [String: Any]
            else { continue }
            if object["type"] as? String == "answers", let first = (object["items"] as? [[String: Any]])?.first,
               let title = first["title"] as? String, let answer = first["answer"] as? String {
                return "\(title)：\(answer)"
            }
            for key in ["title", "header", "question", "label", "name"] {
                if let words = object[key] as? String, !words.isEmpty { return words }
            }
            for value in object.values {
                guard let first = (value as? [[String: Any]])?.first else { continue }
                for key in ["title", "header", "question", "label"] {
                    if let words = first[key] as? String, !words.isEmpty { return words }
                }
            }
        }
        return text.contains("```kilo") ? "卡片" : nil
    }

    /// True when a message, as the conversation holds it, is the one `quote` names: the same author, and the same
    /// start. A quote written by another rule (an older build) still finds a message that starts with its words.
    public static func names(_ quote: Quote, text: String, fromKilo: Bool, picture: Bool = false) -> Bool {
        guard (quote.author == .kilo) == fromKilo else { return false }
        if let own = Self.quote(text, fromKilo: fromKilo, picture: picture), own.text == quote.text { return true }
        var start = quote.text
        if start.hasSuffix("…") { start.removeLast() }
        return start.count >= 4 && excerpt(text, fromKilo: fromKilo).hasPrefix(start)
    }
}

/// The words of a reply in each app's own language, as `NotSentRow` has them.
public struct QuoteWords: Sendable {
    let kilo: String, person: String, reply: String, cancel: String, go: String
    public static let phone = QuoteWords(kilo: "Kilo", person: "你", reply: "回覆", cancel: "取消回覆", go: "跳到原訊息")
    public static let mac = QuoteWords(kilo: "Kilo", person: "You", reply: "Reply", cancel: "Cancel Reply", go: "Show the message")

    /// Who wrote the quoted message.
    public func name(_ author: Quote.Author) -> String { author == .kilo ? kilo : person }
    /// The action, and with an author what the composer's bar says: 回覆 Kilo, Reply to Kilo.
    public var action: String { reply }
    public func replying(to author: Quote.Author) -> String {
        reply == "Reply" ? "Reply to \(name(author))" : "\(reply) \(name(author))"
    }
}

/// The line above the person's bubble that names the message it answers, as the portal's chat shows it: a bar on
/// its leading edge, who wrote it, and its start on one line, quiet. A tap goes to that message.
public struct QuoteLine: View {
    let quote: Quote
    let words: QuoteWords
    let go: () -> Void

    public init(_ quote: Quote, words: QuoteWords, go: @escaping () -> Void) {
        self.quote = quote
        self.words = words
        self.go = go
    }

    public var body: some View {
        Button(action: go) {
            VStack(alignment: .leading, spacing: 0) {
                Text(words.name(quote.author)).fontWeight(.medium)
                Text(quote.text)
            }
            .font(.footnote)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .padding(.leading, Space.small)
            .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: ChatMetrics.quoteRule) }
            .frame(minHeight: ChatMetrics.quoteTap)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(words.replying(to: quote.author)): \(quote.text)")
        .accessibilityHint(words.go)
        .help(words.go)
        .layoutProbe("quote")
    }
}

/// Above the composer's words while a reply is being written: the reply arrow, who wrote the message, its start on
/// one line, and a button that cancels the reply. As the portal's composer shows it.
public struct QuoteBar: View {
    let quote: Quote
    let words: QuoteWords
    let cancel: () -> Void

    public init(_ quote: Quote, words: QuoteWords, cancel: @escaping () -> Void) {
        self.quote = quote
        self.words = words
        self.cancel = cancel
    }

    public var body: some View {
        HStack(spacing: Space.medium) {
            Image(systemName: "arrowshape.turn.up.left")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(words.replying(to: quote.author)).fontWeight(.medium)
                Text(quote.text).foregroundStyle(.secondary)
            }
            .font(.footnote)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(words.cancel, systemImage: "xmark", action: cancel)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .tint(.primary)
                .help(words.cancel)
        }
        .padding(.leading, Space.small)
        .layoutProbe("quoteBar")
    }
}
