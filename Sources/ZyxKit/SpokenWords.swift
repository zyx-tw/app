import Foundation

/// Words the person said, put after what the field already holds.
public enum SpokenWords {
    /// What the field shows: `before` as it was, then `said`. A space goes between them only where two Latin words or
    /// numbers would run together; Chinese takes none.
    public static func join(_ before: String, _ said: String) -> String {
        let said = tidy(said)
        guard let last = before.last, let first = said.first else { return before + said }
        let latin = { (c: Character) in c.isASCII && (c.isLetter || c.isNumber) }
        let sentence = { (c: Character) in c.isASCII && c.isPunctuation }
        return before + (latin(first) && (latin(last) || sentence(last)) ? " " : "") + said
    }

    /// The recognizer leaves a space before a full-width mark (「合併 ，然後」) and at the ends.
    static func tidy(_ said: String) -> String {
        said.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(/\s+([，。、？！：；])/) { String($0.output.1) }
    }
}
