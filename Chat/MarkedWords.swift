import SwiftUI
#if canImport(ZyxKit)
// The iPhone app compiles ZyxKit's files into itself; the Mac takes the module.
import ZyxKit
#endif

/// The person's words with each mark for a picture or a file (`[image 2]`, Claude Code's `[Image #6]`) read as
/// words in the accent color, "圖片2": the same on the Mac and the iPhone, in the bubble as in the field.
public func markedWords(_ text: String, words: (String) -> Text = { Text($0) }) -> Text {
    guard PictureMarks.has(text) else { return words(text) }
    return PictureMarks.pieces(text).reduce(Text("")) { shown, piece in
        switch piece {
        case .words(let part): Text("\(shown)\(words(part))")
        case .mark(let label): Text("\(shown)\(Text(PictureMarks.shown(label)).foregroundStyle(Color.accentColor))")
        }
    }
}
