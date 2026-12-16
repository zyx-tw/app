import AppKit
import Chat
import SwiftUI
import Testing
import ZyxUI
@testable import Desk

// 12-16, the owner's Mac: Kilo's last reply stayed under the composer, cut off (#302). It came while their fingers were
// on the trackpad a few points from the end: the new row moved the end away, and the view took that for the person
// scrolling up. These scroll the real rows with trackpad events, in a window that is never ordered front.

@MainActor private struct Conversation: View {
    let session: Session
    @State private var position = ScrollPosition(edge: .bottom)

    var body: some View {
        ScrollView { ChatRows(session: session, hit: nil, still: false).equatable().padding(inset) }
            .followsBottom($position, sends: 0, session: session, still: false)
            .safeAreaBar(edge: .bottom) { Color.gray.frame(height: ChatMetrics.composerEmpty) }
    }
}

@MainActor @Suite(.serialized) struct FollowTests {
    private enum Phase: Int64 { case began = 1, changed = 2, ended = 4 }

    /// A conversation taller than its window, at its end, and the scroll view in it.
    @MainActor private final class Desk {
        let session = Session("00000000-0000-4000-8000-0000000000aa")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 930, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
        let view: NSView
        let scroll: NSScrollView

        init() throws {
            for i in 0..<60 { session.append(i % 2 == 0 ? .you : .claude, "Message \(i)") }
            window.isReleasedWhenClosed = false
            view = NSHostingView(rootView: Conversation(session: session))
            window.contentView = view
            let end = Date().addingTimeInterval(1)
            while Date() < end { view.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.016)) }
            func find(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first }
            scroll = try #require(find(view))
        }

        func wait(_ seconds: Double) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { view.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.016)) }
        }

        /// Fingers on the trackpad: `up` points toward the older messages.
        func move(_ phase: Phase, up: Int32 = 0) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: up, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
            scroll.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
            wait(0.02)
        }

        /// How far the end is below what shows above the composer.
        var below: CGFloat { (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.maxY + scroll.contentInsets.bottom }

        /// As it went: the person's message, the working row, then the reply in that row's place.
        func ask() { session.append(.you, "Breakfast", working: true); wait(1) }
        func reply() {
            session.append(.claude, "Breakfast is logged, about 178 kcal. The label does not say the protein.\nSecond line.", working: false)
        }
    }

    @Test func aReplyThatComesUnderTheirFingersNearTheEndIsShown() throws {
        let desk = try Desk()
        defer { desk.window.close() }
        desk.ask()
        try desk.move(.began)
        try desk.move(.changed, up: 6); try desk.move(.changed, up: 6)
        desk.reply()
        desk.wait(0.3)
        try desk.move(.ended)
        desk.wait(2)
        #expect(desk.below <= 1, "the end is \(desk.below) below what shows")
    }

    @Test func aPersonWhoScrollsUpAsAReplyComesIsLeftThere() throws {
        let desk = try Desk()
        defer { desk.window.close() }
        desk.ask()
        try desk.move(.began)
        try desk.move(.changed, up: 6)
        desk.reply()
        desk.wait(0.2)
        for _ in 0..<4 { try desk.move(.changed, up: 80) }
        try desk.move(.ended)
        desk.wait(1)
        desk.reply()
        desk.wait(1)
        #expect(desk.below > 250, "pulled back to \(desk.below) from the end")
    }

    @Test func aPersonReadingAboveStaysAndOneAtTheEndFollows() throws {
        let desk = try Desk()
        defer { desk.window.close() }
        desk.ask()
        desk.reply(); desk.wait(1.5)
        #expect(desk.below <= 1)
        try desk.move(.began)
        for _ in 0..<3 { try desk.move(.changed, up: 80) }
        try desk.move(.ended)
        desk.wait(0.3)
        desk.reply(); desk.wait(1)
        #expect(desk.below > 200)
    }
}
