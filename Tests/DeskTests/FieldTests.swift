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
    let one = try #require(BadgeField.height(of: view, font: font, lines: 8))
    var told = 0
    view.composing = { told += 1 }
    view.setMarkedText("ㄋㄧˇㄏㄠˇㄋㄧˇㄏㄠˇㄋㄧˇㄏㄠˇㄋㄧˇㄏㄠˇ", selectedRange: NSRange(location: 0, length: 0),
                       replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.hasMarkedText())
    #expect(told == 1)
    let composing = try #require(BadgeField.height(of: view, font: font, lines: 8))
    #expect(composing > one * 1.5, "composing took \(composing), one line is \(one)")
    view.unmarkText()
    #expect(told >= 2, "unmarking told \(told)")
}

/// A mark is one character in the field, reads "圖片2", and goes back to `[image 2]` in the draft.
@MainActor @Test func aMarkIsOneUnitThatReadsAsWords() throws {
    let (view, font) = field(width: 400)
    let item = Attachment(name: "a.png", kind: .picture(mediaType: "image/png", data: Data()), tag: "[image 2]")
    let field = BadgeField(text: .constant(""), height: .constant(0), attached: [item], font: font, editable: true,
                           keys: FieldKeys(send: { false }, tab: { false }, up: { false }, down: { false }, escape: { false }))
    view.textStorage?.setAttributedString(field.render("看 [image 2] 這張"))
    #expect(view.textStorage?.length == "看 x 這張".count)
    #expect(BadgeField.plain(view.textStorage) == "看 [image 2] 這張")
    // As tall as a line of words: a mark never makes its line taller.
    let picture = Badge.picture("圖片2", font: font)
    #expect(picture.size.height == ceil(font.ascender - font.descender))
}
