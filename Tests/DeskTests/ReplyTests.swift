import AppKit
import Chat
import Foundation
import SwiftUI
import ZyxUI
import Testing
import ZyxKit
@testable import Desk

// #357: a reply to one message on the Mac, as the portal's chat has it. These check what the Mac sends and shows,
// with no window and no connection.

@MainActor private func taken(_ uuid: String, _ text: String) -> String {
    let record: [String: Any] = ["type": "user", "isReplay": true, "uuid": uuid, "message": ["role": "user", "content": text]]
    return String(decoding: try! JSONSerialization.data(withJSONObject: record), as: UTF8.self)
}

@MainActor @Suite struct DeskReplyTests {
    private func session() -> Session {
        let session = Session("00000000-0000-4000-8000-0000000000bb")
        session.restore([
            RemoteMessage(id: "m0", role: .user, text: "部署了嗎"),
            RemoteMessage(id: "m1", role: .assistant, text: "部署好了，**對照圖**在 dev.zyx.tw。"),
            RemoteMessage(id: "m2", role: .user, text: "好"),
        ])
        return session
    }

    @Test func aReplyShowsItsQuoteAboveTheWordsAndTheBarLetsGo() throws {
        let session = session()
        let kilo = try #require(session.rows.first { $0.kind == .claude })
        session.reply(to: kilo)
        #expect(session.replying == Quote(author: .kilo, text: "部署好了，對照圖在 dev.zyx.tw。"))
        session.send("哪一張是新的")
        #expect(session.replying == nil)
        let mine = try #require(session.outbox.first)
        #expect(mine.text == "哪一張是新的")
        #expect(mine.quote?.text == "部署好了，對照圖在 dev.zyx.tw。")
        // kilod hands back what Claude Code took: the words with the tag, shown as the same bubble with its quote.
        session.hear(taken(mine.uuid, Quote.wrap("哪一張是新的", mine.quote)))
        let row = try #require(session.rows.first { $0.uuid == mine.uuid })
        #expect(row.text == "哪一張是新的" && row.quote == mine.quote)
    }

    @Test func aCommandGoesWithoutTheQuoteAndLeavesTheReplyForTheWords() {
        let session = session()
        session.reply(to: session.rows[1])
        session.send("/model")
        #expect(session.replying != nil)
        #expect(session.rows.last?.text == "/model" && session.rows.last?.quote == nil)
    }

    @Test func aReplySentFromThePhoneShowsItsQuote() throws {
        let session = session()
        session.hear(taken("22222222-2222-4222-8222-222222222222",
                           Quote.wrap("那就這樣", Quote(author: .person, text: "部署了嗎"))))
        let row = try #require(session.rows.last)
        #expect(row.kind == .you && row.text == "那就這樣" && row.quote?.author == .person)
    }

    @Test func aReplyReadBackCarriesItsQuoteAndAClickFlashesTheMessage() throws {
        let session = session()
        var reply = RemoteMessage(id: "m3", role: .user, text: "收到")
        reply.quote = Quote(author: .kilo, text: "部署好了，對照圖在 dev.zyx.tw。")
        session.restore(session.rows.isEmpty ? [] : [
            RemoteMessage(id: "m0", role: .user, text: "部署了嗎"),
            RemoteMessage(id: "m1", role: .assistant, text: "部署好了，**對照圖**在 dev.zyx.tw。"),
            RemoteMessage(id: "m2", role: .user, text: "好"),
            reply,
        ])
        let row = try #require(session.rows.last)
        #expect(row.quote == reply.quote)
        session.go(to: try #require(row.quote), from: row.id)
        #expect(session.flashed == session.rows.first { $0.kind == .claude }?.id)
    }
}

/// The Mac's reply drawn off screen, as the conversation and the composer show it: the quote sits above the person's
/// bubble, and the bar above the words names the message being answered. `ZYX_REPLY_SHOT=<file.png>` keeps a picture.
@MainActor @Suite(.serialized) struct DeskReplyLayoutTests {
    @Test func theQuoteSitsAboveTheBubbleAndTheBarAboveTheWords() throws {
        let session = Session("00000000-0000-4000-8000-0000000000cc")
        var reply = RemoteMessage(id: "m2", role: .user, text: "哪一張是新的？")
        reply.quote = Quote(author: .kilo, text: "部署好了，對照圖在 dev.zyx.tw。")
        session.restore([
            RemoteMessage(id: "m0", role: .user, text: "部署了嗎"),
            RemoteMessage(id: "m1", role: .assistant, text: "部署好了，**對照圖**在 dev.zyx.tw。"),
            reply,
        ])
        session.reply(to: try #require(session.rows.first { $0.kind == .claude }))
        let view = VStack(spacing: Space.medium) {
            ChatRows(session: session, hit: nil, still: true)
            ComposerBar {
                QuoteBar(try! #require(session.replying), words: .mac) {}
            } add: { EmptyView() } field: { Text("左邊那張？").foregroundStyle(.secondary) } send: {
                Image(systemName: "arrow.up").frame(width: 32, height: 32)
            }
        }
        .padding(Space.large)
        .background(Color(nsColor: .windowBackgroundColor))
        LayoutProbe.on = true
        LayoutProbe.reset()
        let host = NSHostingView(rootView: view.frame(width: 640).fixedSize(horizontal: false, vertical: true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 520), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        defer { window.close(); LayoutProbe.on = false }
        let quote = try #require(LayoutProbe.all("quote").first)
        let bar = try #require(LayoutProbe.all("quoteBar").first)
        let items = LayoutProbe.all("chat.item").sorted { $0.minY < $1.minY }
        let last = try #require(items.last)
        #expect(quote.minY >= last.minY && quote.maxY <= last.maxY, "the quote is not in the reply's row")
        #expect(bar.maxY <= (LayoutProbe.all("composer.send").first?.minY ?? .infinity) + 1, "the bar is not above the words")
        if let path = ProcessInfo.processInfo.environment["ZYX_REPLY_SHOT"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
