import Foundation

/// The message a message of the person's answers, as the portal's chat does it (a reply, not a thread): one line of
/// the earlier message above the new one. It lives in the message's own words, so the transcript keeps it and Kilo
/// reads it: a tag on the first line, `<reply-to author="kilo">the start of the earlier message</reply-to>`, then a
/// blank line and the words. kilod puts it there for the phone (`RemoteSend.quote`), the Mac for itself, and both
/// take it off again when they read the transcript, so it shows as the line above the bubble, never as words.
public struct Quote: Codable, Equatable, Hashable, Sendable {
    public enum Author: String, Codable, Sendable {
        /// Kilo's message.
        case kilo
        /// The person's own earlier message.
        case person
    }

    public let author: Author
    /// The start of the earlier message, one line: what the line above the bubble shows, and how the message is found
    /// again in the conversation.
    public let text: String

    /// The most of the earlier message a quote carries: a long message goes by its start.
    public static let longest = 80
    /// The tag's name. A message that only looks like one (the tag not on its first line) stays words.
    static let tag = "reply-to"

    /// `text` is cut to one line of at most `longest` characters, with no `<` or `>`, so it never closes the tag.
    public init(author: Author, text: String) {
        self.author = author
        self.text = Self.line(text)
    }

    /// One line of words: whitespace and line breaks as single spaces, angle brackets as their look-alikes, cut at
    /// `longest` with an ellipsis.
    public static func line(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        return flat.count > longest ? String(flat.prefix(longest - 1)) + "…" : flat
    }

    /// The message to send: the quote's tag on the first line, then the words. A command (`/model`, `!ls`) goes as
    /// typed, since a tag before it would stop it being one; so do no words (a quote needs words to sit above),
    /// words with no quote, and a quote of nothing. `typed` is what the person typed when `words` holds more (the
    /// paths of files before it): a command is known by that.
    public static func wrap(_ words: String, _ quote: Quote?, typed: String? = nil) -> String {
        let typed = typed ?? words
        guard let quote, !quote.text.isEmpty, !words.isEmpty, !typed.hasPrefix("/"), !typed.hasPrefix("!") else { return words }
        return "<\(tag) author=\"\(quote.author.rawValue)\">\(quote.text)</\(tag)>\n\n" + words
    }

    /// A message read back: its quote, and the words without the tag. Words with no tag on their first line come back
    /// as they were.
    public static func split(_ message: String) -> (quote: Quote?, words: String) {
        guard message.hasPrefix("<\(tag) "),
              let match = message.prefixMatch(of: /<reply-to author="(?<author>kilo|person)">(?<text>[^<>\n]*)<\/reply-to>[ \t]*(\n+|$)/),
              let author = Author(rawValue: String(match.output.author)) else { return (nil, message) }
        let quote = Quote(author: author, text: String(match.output.text))
        return (quote.text.isEmpty ? nil : quote, String(message[match.range.upperBound...]))
    }
}
