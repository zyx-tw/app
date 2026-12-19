import AppKit
import Chat
import SwiftUI
import Testing
@testable import Desk

// #353, the owner: a message taller than the composer could not be read to its end. The composer's real field
// (`MarkField`) in a window that is never ordered front, filled from outside as history, a command or a share fill it.

@MainActor @Observable private final class Draft {
    var text = ""
    var height: CGFloat = 18
}

@MainActor private struct Composer: View {
    @Bindable var draft: Draft
    let font: NSFont

    var body: some View {
        MarkField(text: $draft.text, height: $draft.height, attached: [], font: font, editable: true,
                  keys: FieldKeys(send: { false }, tab: { false }, up: { false }, down: { false }, escape: { false }))
            .frame(height: draft.height)
            .frame(width: 400, height: 400, alignment: .bottom)
    }
}

/// Lets the main queue run too: the field sets its height in a block on it, which a nested run loop never reaches.
@MainActor private func settle(_ view: NSView, _ seconds: Double = 0.5) async {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { view.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(16)) }
}

/// The field's height rule: a line at least, `ComposerField.lines` at most, and the inset on top.
@Test func theFieldGrowsToItsMostLinesAndNoFurther() {
    #expect(ComposerField.height(words: 0, line: 20) == 20)
    #expect(ComposerField.height(words: 60, line: 20, inset: 16) == 76)
    #expect(ComposerField.height(words: 20 * 40, line: 20, inset: 16) == 20 * CGFloat(ComposerField.lines) + 16)
}

/// 40 lines put in from outside: the field stops at its most lines, shows the last one, and scrolls back to the first.
@MainActor @Test func aLongDraftShowsItsLastLineAndScrolls() async throws {
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let draft = Draft()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered,
                          defer: false)
    window.isReleasedWhenClosed = false
    // Light, so the words show on the picture's white whatever the Mac's own appearance.
    window.appearance = NSAppearance(named: .aqua)
    let host = NSHostingView(rootView: Composer(draft: draft, font: font))
    window.contentView = host
    await settle(host)
    draft.text = (1...40).map { "line \($0)" }.joined(separator: "\n")
    await settle(host, 1)

    func find(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first }
    let scroll = try #require(find(host))
    let words = try #require(scroll.documentView)
    let line = NSLayoutManager().defaultLineHeight(for: font)
    #expect(abs(scroll.frame.height - line * CGFloat(ComposerField.lines)) <= 1, "the field is \(scroll.frame.height) tall")
    let shown = scroll.contentView.bounds
    #expect(words.frame.height > shown.height * 3, "the words are \(words.frame.height) tall")
    // The last line in sight: CI's Mac, with scroll bars that take room, stops a few points past the end.
    #expect(shown.maxY >= words.frame.height - 1, "the field shows \(shown), the words end at \(words.frame.height)")

    // The field as drawn, for the change's pictures: AppKit's own views draw into a bitmap, a SwiftUI host does not.
    if let folder = ProcessInfo.processInfo.environment["ZYX_SHOTS"],
       let picture = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) {
        scroll.cacheDisplay(in: scroll.bounds, to: picture)
        let image = NSImage(size: scroll.bounds.size)
        image.lockFocus()
        NSColor.white.setFill()
        scroll.bounds.fill()
        picture.draw(in: scroll.bounds)
        image.unlockFocus()
        if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: folder).appending(path: "mac-composer.png"))
        }
    }

    scroll.contentView.scroll(to: .zero)
    #expect(scroll.contentView.bounds.minY == 0, "the field does not scroll back to its first line")
    window.close()
}
