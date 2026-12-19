import CoreGraphics

/// How tall the composer's words grow, the same rule on the Mac and the iPhone (#353): one line at least, `lines` at
/// most; past that the field keeps its height and scrolls inside, with the caret's line in sight. Each platform's text
/// view measures its words and asks here; only the text view itself is per platform.
public enum ComposerField {
    /// The most lines the field shows before it scrolls.
    public static let lines = 8

    /// The field's height for words that take `words` points in lines `line` points tall, plus the text view's own
    /// room above and below them (`inset`, both together).
    public static func height(words: CGFloat, line: CGFloat, inset: CGFloat = 0) -> CGFloat {
        (min(max(words, line), line * CGFloat(lines)) + inset).rounded(.up)
    }

}
