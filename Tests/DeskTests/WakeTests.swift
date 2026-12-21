import AppKit
import Chat
import SwiftUI
import Testing
import ZyxKit
import ZyxUI
@testable import Desk

// 12-21 (#422): a tab with history, idle, opened blank on the Mac, and its rows showed only after the next send. A tab
// shown for the first time, or one that rested and let go of its rows, opens with no rows and gets them all at once
// from kilod's `messages`. These draw that: an empty conversation on screen, then the conversation read back.

@MainActor private struct Opened: View {
    let session: Session
    @State private var position = ScrollPosition(edge: .bottom)

    var body: some View {
        ScrollView {
            // As `ChatView` draws them.
            ChatRows(session: session, hit: nil, still: false)
                .equatable()
                .padding(inset)
        }
        .overlay {
            if session.rows.isEmpty { ProgressView().controlSize(.small).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.15), value: session.rows.isEmpty)
        .followsBottom($position, sends: 0, session: session, still: false)
        .safeAreaBar(edge: .bottom) {
            Color.gray.frame(height: ChatMetrics.composerEmpty).layoutProbe("wake.bar")
        }
    }
}

private let onScreenAllowed = ProcessInfo.processInfo.environment["CI"] != nil
    || ProcessInfo.processInfo.environment["ZYX_ONSCREEN_TESTS"] == "1"

@MainActor
@Suite(.serialized, .enabled(if: onScreenAllowed, "on-screen: runs on CI or with ZYX_ONSCREEN_TESTS=1"))
struct WakeTests {
    static let height: CGFloat = 500

    private func settle(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func open(_ session: Session) -> NSWindow {
        LayoutProbe.on = true
        LayoutProbe.reset()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: Self.height), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Opened(session: session))
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        settle(0.4)
        return window
    }

    /// The conversation kilod reads back: words of every length, as a real one has.
    private func history(_ count: Int) -> [RemoteMessage] {
        (0..<count).map { i in
            let words = i % 7 == 3 ? String(repeating: "A longer answer that wraps over several lines. ", count: 12) : "Message \(i)"
            return RemoteMessage(id: "m\(i)", role: i % 2 == 0 ? .user : .assistant, text: words)
        }
    }

    /// The rows drawn inside the window, and the bar's top, once they hold still or `most` seconds pass.
    private func shown(most: Double = 3) -> (rows: [CGRect], bar: CGFloat?) {
        let end = Date().addingTimeInterval(most)
        var rows: [CGRect] = []
        while Date() < end {
            settle(0.1)
            rows = LayoutProbe.all("chat.item").filter { $0.maxY > 0 && $0.minY < Self.height }
            if !rows.isEmpty { break }
        }
        settle(0.6)
        rows = LayoutProbe.all("chat.item").filter { $0.maxY > 0 && $0.minY < Self.height }
        return (rows, LayoutProbe.all("wake.bar").first?.minY)
    }

    @Test(arguments: [12, 120, 400])
    func aConversationReadBackIntoAnEmptyTabShowsItsEnd(count: Int) throws {
        let session = Session("00000000-0000-4000-8000-0000000000aa")
        let window = open(session)
        defer { window.close(); LayoutProbe.on = false }
        settle(0.3)
        session.restore(history(count))
        let (rows, bar) = shown()
        #expect(!rows.isEmpty, "no row drawn in the window after \(count) rows were read back")
        let bottom = try #require(rows.map(\.maxY).max(), "no row")
        let top = try #require(bar)
        #expect(bottom <= top + 1 && bottom > top - ChatMetrics.end - Space.section * 3,
                "the newest row ends at \(bottom), the bar is at \(top)")
    }
}
