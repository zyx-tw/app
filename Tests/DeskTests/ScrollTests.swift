import AppKit
import Chat
import SwiftUI
import Testing
import ZyxKit
import ZyxUI
@testable import Desk

// 12-10, the owner: after sending, Claude started working but the conversation did not scroll; the Working row sat
// under the composer and new rows grew below it. These draw the real rows (`ChatRows`) in a scroll that follows the
// bottom (`followsBottom`) under a composer-sized bar, and measure where the newest row is.

/// What the composer did: the count of sends, as `ChatView` keeps it.
@MainActor @Observable private final class Composer {
    var sends = 0
}

@MainActor private struct Conversation: View {
    let session: Session
    let composer: Composer
    @State private var position = ScrollPosition(edge: .bottom)

    var body: some View {
        ScrollView {
            ChatRows(session: session, hit: nil, still: false).padding(inset)
        }
        .followsBottom($position, sends: composer.sends, session: session, still: false)
        .safeAreaBar(edge: .bottom) {
            Color.gray.frame(height: ChatMetrics.composerEmpty).layoutProbe("test.bar")
        }
    }
}

@MainActor private func settle(_ seconds: Double = 0.4) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

/// Waits, up to `most` seconds, until the newest row sits just above the bar (within a point, a pixel at 1x, where
/// CI lands the scroll on a third of a point): a slower Mac (CI's VM) may finish the
/// scroll's spring later than a fixed wait. A view that does not follow never gets there, so the check still fails.
@MainActor private func settledAtBottom(most: Double = 3) {
    let end = Date().addingTimeInterval(most)
    while Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if let (row, bar) = try? edges(), row <= bar + 1, row > bar - ChatMetrics.end - Space.section * 3 { return }
    }
}

/// The newest row's bottom and the bar's top, in the window.
@MainActor private func edges() throws -> (row: CGFloat, bar: CGFloat) {
    // Only rows in the window: a lazy stack may lay out a row it does not show, below the window (CI, 12-10).
    let rows = LayoutProbe.all("chat.item").filter { $0.minY < ScrollTests.height }
    let bar = try #require(LayoutProbe.all("test.bar").first)
    let last = try #require(rows.max { $0.maxY < $1.maxY })
    // AppKit's window coordinates grow upward; SwiftUI's global frames grow downward.
    return (last.maxY, bar.minY)
}

/// These put a window on screen, so they run on CI's Mac (`CI` is set there) or with `ZYX_ONSCREEN_TESTS=1`, never in
/// front of the owner on their own Mac (AGENTS.md, Testing on the Mac).
private let onScreenAllowed = ProcessInfo.processInfo.environment["CI"] != nil
    || ProcessInfo.processInfo.environment["ZYX_ONSCREEN_TESTS"] == "1"

@MainActor
@Suite(.serialized, .enabled(if: onScreenAllowed, "on-screen: runs on CI or with ZYX_ONSCREEN_TESTS=1"))
struct ScrollTests {
    static let height: CGFloat = 500
    private let composer = Composer()

    private func open(_ session: Session) -> NSWindow {
        LayoutProbe.on = true
        LayoutProbe.reset()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: Self.height), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Conversation(session: session, composer: composer))
        // On screen, so animations run as they do for the person.
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        settle()
        print("ScrollTests: window visible \(window.occlusionState.contains(.visible)), screens \(NSScreen.screens.count)")
        return window
    }

    private func long() -> Session {
        let session = Session("00000000-0000-4000-8000-0000000000aa")
        for i in 0..<30 { session.append(i % 2 == 0 ? .you : .claude, "Message \(i), long enough to wrap a little in the window.") }
        return session
    }

    @Test func aSentMessageAndTheWorkAfterItShowAboveTheBar() throws {
        let session = long()
        let window = open(session)
        defer { window.close(); LayoutProbe.on = false }
        // As the composer sends: the scroll is asked to the bottom, the message comes back from kilod a moment
        // later, and the first step right after it.
        composer.sends += 1
        settle(0.05)
        session.append(.you, "What about the other tabs?", working: true)
        settle(0.15)
        session.append(.tool, "Read the tabs")
        settledAtBottom()
        let (row, bar) = try edges()
        #expect(row <= bar + 1, "the newest row ends at \(row), under the bar at \(bar)")
        #expect(row > bar - ChatMetrics.end - Space.section * 3, "the newest row ends at \(row), far above the bar at \(bar)")
    }

    @Test func aStreamOfRowsStaysPinnedToTheBottom() throws {
        let session = long()
        let window = open(session)
        defer { window.close(); LayoutProbe.on = false }
        composer.sends += 1
        settle(0.05)
        session.append(.you, "Go", working: true)
        settle(0.1)
        for i in 0..<20 {
            session.append(i % 3 == 0 ? .claude : .tool, "Step \(i) of the work, written as it happens.")
            settle(0.1)
        }
        settledAtBottom()
        let (row, bar) = try edges()
        #expect(row <= bar + 1, "the newest row ends at \(row), under the bar at \(bar)")
        #expect(row > bar - ChatMetrics.end - Space.section * 3, "the newest row ends at \(row), far above the bar at \(bar)")
    }

    @Test func aNewTurnInALongOpenWindowShowsItsReplyAboveTheBar() throws {
        // #302 as it went: rows read back, over a thousand live ones since, then a photo, a step and the reply.
        let session = Session("00000000-0000-4000-8000-0000000000aa")
        session.restore((0..<400).map { RemoteMessage(id: "m\($0)", role: $0 % 2 == 0 ? .user : .assistant,
                                                      text: $0 == 382 ? String(repeating: "An old and tall message. ", count: 60) : "Old \($0)") })
        for i in 0..<1378 { session.append(i % 2 == 0 ? .you : .claude, "Live \(i)") }
        let window = open(session)
        defer { window.close(); LayoutProbe.on = false }
        composer.sends += 1
        session.append(.you, "Breakfast", working: true)
        settle(0.1)
        session.append(.tool, "Log the meal")
        settle(0.1)
        session.append(.claude, "Breakfast is logged.", working: false)
        settledAtBottom()
        let (row, bar) = try edges()
        #expect(row <= bar + 1, "the newest row ends at \(row), under the bar at \(bar)")
        #expect(row > bar - ChatMetrics.end - Space.section * 3, "the newest row ends at \(row), far above the bar at \(bar)")
    }

    @Test func aReplyThatComesWhileASendWaitsLeavesBothAboveTheBar() throws {
        let session = long()
        let window = open(session)
        defer { window.close(); LayoutProbe.on = false }
        composer.sends += 1
        session.send("A message on its way")
        settle(0.2)
        session.append(.claude, "A reply to the one before, long enough to wrap a little in the window and grow it.")
        settledAtBottom()
        let (row, bar) = try edges()
        #expect(row <= bar + 1, "the newest row ends at \(row), under the bar at \(bar)")
        #expect(row > bar - ChatMetrics.end - Space.section * 3, "the newest row ends at \(row), far above the bar at \(bar)")
        // Not sent: its retry is above the bar too.
        session.hear(#"{"type":"system","subtype":"kilo_unsent","uuid":"\#(session.outbox[0].uuid)"}"#)
        settledAtBottom()
        let failed = try edges()
        #expect(failed.row <= failed.bar + 1, "the retry ends at \(failed.row), under the bar at \(failed.bar)")
    }
}
