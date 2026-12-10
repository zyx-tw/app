import AppKit
import Testing
@testable import Desk

@MainActor
private func field(width: CGFloat = 120) -> (PlainTextView, NSFont) {
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let view = PlainTextView(frame: NSRect(x: 0, y: 0, width: width, height: 20))
    view.isVerticallyResizable = true
    view.textContainer?.widthTracksTextView = true
    view.textContainer?.lineFragmentPadding = 0
    view.textContainerInset = .zero
    view.font = font
    view.typingAttributes = [.font: font]
    return (view, font)
}

/// Words still in the input method take room: the field grows with them before they are committed.
@MainActor @Test func theFieldGrowsWithWordsStillBeingComposed() throws {
    let (view, font) = field()
    let one = try #require(MarkField.height(of: view, font: font, lines: 8))
    var told = 0
    view.composing = { told += 1 }
    view.setMarkedText("ㄋㄧˇㄏㄠˇㄋㄧˇㄏㄠˇㄋㄧˇㄏㄠˇㄋㄧˇㄏㄠˇ", selectedRange: NSRange(location: 0, length: 0),
                       replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.hasMarkedText())
    #expect(told == 1)
    let composing = try #require(MarkField.height(of: view, font: font, lines: 8))
    #expect(composing > one * 1.5, "composing took \(composing), one line is \(one)")
    view.unmarkText()
    #expect(told >= 2, "unmarking told \(told)")
}

/// A mark reads "圖片2" in the field, goes back to `[image 2]` in the draft, and is one unit: the caret skips it and
/// one Backspace takes all of it.
@MainActor @Test func aMarkIsOneUnitThatReadsAsWords() throws {
    let (view, font) = field(width: 400)
    let item = Attachment(name: "a.png", kind: .picture(mediaType: "image/png", data: Data()), tag: "[image 2]")
    let field = MarkField(text: .constant(""), height: .constant(0), attached: [item], font: font, editable: true,
                          keys: FieldKeys(send: { false }, tab: { false }, up: { false }, down: { false }, escape: { false }))
    let storage = try #require(view.textStorage)
    storage.setAttributedString(field.render("看 [image 2] 這張"))
    #expect(storage.string == "看 圖片2 這張")
    #expect(MarkField.plain(storage) == "看 [image 2] 這張")
    let coordinator = MarkField.Coordinator(field)
    coordinator.view = view
    view.delegate = coordinator
    // The caret moving right into the mark lands after it; moving left, before it.
    let into = coordinator.textView(view, willChangeSelectionFromCharacterRange: NSRange(location: 2, length: 0),
                                    toCharacterRange: NSRange(location: 3, length: 0))
    #expect(into == NSRange(location: 5, length: 0))
    let back = coordinator.textView(view, willChangeSelectionFromCharacterRange: NSRange(location: 5, length: 0),
                                    toCharacterRange: NSRange(location: 4, length: 0))
    #expect(back == NSRange(location: 2, length: 0))
    // Backspace after it takes the whole mark.
    view.setSelectedRange(NSRange(location: 5, length: 0))
    #expect(!coordinator.textView(view, shouldChangeTextIn: NSRange(location: 4, length: 1), replacementString: ""))
    #expect(storage.string == "看  這張")
    #expect(MarkField.plain(storage) == "看  這張")
}
