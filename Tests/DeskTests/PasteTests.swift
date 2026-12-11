import AppKit
import Testing
@testable import Desk

// 12-10: ⌘V with a screenshot did nothing on the Mac. The key monitor knew Desk's window by its title, and SwiftUI
// wrote that title from an empty `navigationTitle` (#196), so the picture never reached the composer.

@MainActor private func board() -> NSPasteboard {
    let board = NSPasteboard(name: NSPasteboard.Name("desk-paste-test-\(UUID().uuidString)"))
    board.clearContents()
    return board
}

@MainActor private func picture() -> NSImage {
    let image = NSImage(size: NSSize(width: 40, height: 30))
    image.lockFocus()
    NSColor.systemOrange.setFill()
    NSRect(x: 0, y: 0, width: 40, height: 30).fill()
    image.unlockFocus()
    return image
}

@available(macOS 26, *)
@MainActor @Test func aPastedScreenshotBecomesAnAttachment() {
    let session = Session("00000000-0000-4000-8000-0000000000a1")
    let board = board()
    board.writeObjects([picture()])
    #expect(Tabs.paste(into: session, from: board))
    #expect(session.attached.count == 1)
}

@available(macOS 26, *)
@MainActor @Test func aPictureFileCopiedInFinderBecomesAnAttachment() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("shot.png")
    let rep = NSBitmapImageRep(data: picture().tiffRepresentation!)!
    try rep.representation(using: .png, properties: [:])!.write(to: file)
    let session = Session("00000000-0000-4000-8000-0000000000a2")
    let board = board()
    board.writeObjects([file as NSURL])
    #expect(Tabs.paste(into: session, from: board))
    #expect(session.attached.count == 1)
}

@available(macOS 26, *)
@MainActor @Test func textIsLeftToTheField() {
    let session = Session("00000000-0000-4000-8000-0000000000a3")
    let board = board()
    board.setString("just words", forType: .string)
    #expect(!Tabs.paste(into: session, from: board))
    #expect(session.attached.isEmpty)
}

@available(macOS 26, *)
@MainActor @Test func desksKeysAreKnownByItsWindowWhateverItsTitle() {
    let desk = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    // What SwiftUI's `navigationTitle("")` leaves.
    desk.title = ""
    #expect(Tabs.isDesk(desk, desk))
    let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    other.title = "Desk"
    #expect(!Tabs.isDesk(other, desk))
    #expect(!Tabs.isDesk(nil, desk))
}

@available(macOS 26, *)
@MainActor @Test func homeCountsAsInFrontByDesksWindowWhateverItsTitle() {
    let desk = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    // What SwiftUI's `navigationTitle("")` leaves (#220).
    desk.title = ""
    #expect(Presence.front(active: true, key: desk, desk: desk, visible: true, homeShown: true))
    #expect(!Presence.front(active: true, key: desk, desk: desk, visible: true, homeShown: false))
    #expect(!Presence.front(active: false, key: desk, desk: desk, visible: true, homeShown: true))
    let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    other.title = "Desk"
    #expect(!Presence.front(active: true, key: other, desk: desk, visible: true, homeShown: true))
    #expect(!Presence.front(active: true, key: desk, desk: nil, visible: true, homeShown: true))
}
