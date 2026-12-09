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
        return pieces
    }

    /// Whether the words hold a mark to draw as a badge.
    public static func has(_ text: String) -> Bool {
        pieces(text).contains { if case .mark = $0 { true } else { false } }
    }
}
