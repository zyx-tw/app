import Foundation

/// The marks for pictures in a person's words, shown as badges instead of their text. Desk's composer writes
/// `[image 2]` where a picture goes; Claude Code writes `[Image #6]` for each picture block it took. Both name the
/// same pictures, so where the composer's marks are, Claude Code's are left out; alone, they are numbered in order.
public enum PictureMarks {
    public enum Piece: Equatable, Sendable {
        case words(String)
        /// A badge's label, such as "image 2".
        case mark(String)
    }

    public static func pieces(_ text: String) -> [Piece] {
        let own = text.contains(/\[image \d+\]/)
        var pieces: [Piece] = []
        var rest = text[...]
        var counted = 0
        func words(_ part: Substring) {
            guard !part.isEmpty else { return }
            if case .words(let before)? = pieces.last { pieces[pieces.count - 1] = .words(before + part) }
            else { pieces.append(.words(String(part))) }
        }
        while let found = rest.firstMatch(of: /\[image (\d+)\]|\[Image #(\d+)\]/) {
            words(rest[..<found.range.lowerBound])
            if let number = found.output.1 {
                pieces.append(.mark("image \(number)"))
            } else if !own {
                counted += 1
                pieces.append(.mark("image \(counted)"))
            }
            rest = rest[found.range.upperBound...]
        }
        words(rest)
        return spaced(pieces)
    }

    /// One space on each side of every badge, as between 2 badges, so the last one never touches the words after it.
    /// A badge at the start or end of the words has none on that side; a line break stays a line break.
    static func spaced(_ pieces: [Piece]) -> [Piece] {
        var out: [Piece] = []
        for piece in pieces {
            switch (out.last, piece) {
            case (.mark?, .mark):
                out.append(.words(" "))
                out.append(piece)
            case (.mark?, .words(let words)):
                out.append(.words(words.first?.isWhitespace == true ? words : " " + words))
            case (.words(let before)?, .mark):
                if before.last?.isWhitespace != true { out[out.count - 1] = .words(before + " ") }
                out.append(piece)
            default:
                out.append(piece)
            }
        }
        return out
    }

    /// What a mark reads as, on the Mac and the iPhone, in the field and in the bubble: "圖片2" for `image 2`,
    /// "檔案1" for `file 1`, drawn as words in the accent color.
    public static func shown(_ label: String) -> String {
        let parts = label.split(separator: " ")
        guard parts.count == 2 else { return label }
        switch parts[0] {
        case "image": return "圖片\(parts[1])"
        case "file": return "檔案\(parts[1])"
        default: return label
        }
    }

    /// Whether the words hold a mark to draw as a badge.
    public static func has(_ text: String) -> Bool {
        pieces(text).contains { if case .mark = $0 { true } else { false } }
    }
}
