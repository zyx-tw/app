import AppKit
import Chat
import SwiftUI
import Testing
import ZyxKit
import ZyxUI
@testable import Desk

// 12-10, the owner: "either the objects are misaligned or the text is". The checks were off their rows' middles, the bar's corner ran past
// the send button's, and pictures sat bare. These tests draw the Mac's main pieces and measure where things landed
// (`layoutProbe`): an accessory sits on its row's middle, text in one block starts at one x, a corner nests around
// what is inside it, and what is attached waits above the bar.

/// Draws `view` in a window of `width` and returns once its frames are recorded.
@MainActor private func draw<V: View>(_ view: V, width: CGFloat = 640, height: CGFloat = 700) -> NSWindow {
    LayoutProbe.on = true
    LayoutProbe.frames = [:]
    let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    return window
}

/// Within half a point: frames land on pixel boundaries.
private func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 0.5 }

@MainActor
@Suite(.serialized)
struct LayoutTests {
    private let question = RemoteForm(questions: [
        .init(question: "Which icon set for the deck?", options: [
            .init(label: "Tabler (Recommended)", description: "Even strokes, the most hardware icons"),
            .init(label: "Lucide", description: "Thinner, rounder"),
            .init(label: "Bootstrap"),
        ]),
    ])

    @Test func anOptionsCheckSitsOnItsRowsMiddle() throws {
        let window = draw(FormCard(form: question, send: { _ in }, skip: {}))
        defer { window.close(); LayoutProbe.on = false }
        for number in 0..<3 {
            let row = try #require(LayoutProbe.all("form.row.0.\(number)").first)
            let check = try #require(LayoutProbe.all("form.check.0.\(number)").first)
            #expect(same(check.midY, row.midY), "option \(number): check at \(check.midY), row's middle \(row.midY)")
        }
    }

    @Test func theFormsTextStartsAtOneX() throws {
        let window = draw(FormCard(form: question, send: { _ in }, skip: {}))
        defer { window.close(); LayoutProbe.on = false }
        let starts = LayoutProbe.all(prefix: "form.text.").values.map(\.minX)
        #expect(starts.count >= 5)
        let first = try #require(starts.first)
        #expect(starts.allSatisfy { same($0, first) }, "text starts at \(Set(starts))")
    }

    @Test func theFormsButtonsEndAtTheListsEdge() throws {
        let window = draw(FormCard(form: question, send: { _ in }, skip: {}))
        defer { window.close(); LayoutProbe.on = false }
        let list = try #require(LayoutProbe.all("form.list.0").first)
        let send = try #require(LayoutProbe.all("form.send").first)
        let skip = try #require(LayoutProbe.all("form.skip").first)
        #expect(same(send.maxX, list.maxX), "Send ends at \(send.maxX), the list at \(list.maxX)")
        #expect(skip.maxX < send.minX)
        #expect(same(skip.midY, send.midY))
    }

    @Test func theFormsCornerNestsAroundItsList() {
        #expect(FormCard.cardCorner == ChatMetrics.concentric(FormCard.listCorner, inset: FormCard.cardInset))
    }

    @Test func aFormForSecretsLinesUpItsLabelsAndFields() throws {
        let form = RemoteForm(secret: "The lab wiki's login", fields: ["Account", "Password"])
        let window = draw(FormCard(form: form, send: { _ in }, skip: {}))
        defer { window.close(); LayoutProbe.on = false }
        let starts = LayoutProbe.all(prefix: "form.text.").values.map(\.minX)
        let first = try #require(starts.first)
        #expect(starts.count == 3)
        #expect(starts.allSatisfy { same($0, first) }, "text starts at \(Set(starts))")
        let fields = try (0..<2).map { try #require(LayoutProbe.all("form.field.\($0)").first) }
        #expect(same(fields[0].minX, fields[1].minX), "the hidden fields start at one x")
        for index in 0..<2 {
            let row = try #require(LayoutProbe.all("form.secret.\(index)").first)
            #expect(same(fields[index].midY, row.midY))
        }
    }

    @Test func theComposersCornerIsConcentricWithItsSendButton() throws {
        let window = draw(ComposerBar {
            EmptyView()
        } add: {
            EmptyView()
        } field: {
            Text("words")
        } send: {
            Circle().frame(width: ChatMetrics.send, height: ChatMetrics.send)
        })
        defer { window.close(); LayoutProbe.on = false }
        let bar = try #require(LayoutProbe.all("composer.bar").first)
        let send = try #require(LayoutProbe.all("composer.send").first)
        let right = bar.maxX - send.maxX
        let bottom = bar.maxY - send.maxY
        #expect(same(right, bottom), "send sits \(right) from the right and \(bottom) from the bottom")
        #expect(same(ChatMetrics.composerCorner, send.width / 2 + right))
    }

    @Test func aPictureFillsTheTopOfItsBubbleWithTheWordsUnder() throws {
        // A wide picture and a tall phone screenshot, each filled: a filled picture is bigger than its frame.
        let wide = NSImage(size: NSSize(width: 300, height: 200))
        let tall = NSImage(size: NSSize(width: 390, height: 845))
        let window = draw(PhotoMessage(.person, aspects: [1.5, 390.0 / 845]) { index in
            Image(nsImage: index == 0 ? wide : tall).resizable().scaledToFill()
        } words: {
            Text("The form looks plain")
        }.chatSide(.person))
        defer { window.close(); LayoutProbe.on = false }
        let bubble = try #require(LayoutProbe.all("photo.bubble").first)
        let pictures = LayoutProbe.all("photo.picture")
        try #require(pictures.count == 2)
        let picture = pictures[0], shot = pictures[1]
        let words = try #require(LayoutProbe.all("photo.words").first)
        #expect(same(picture.minX, bubble.minX) && same(picture.maxX, bubble.maxX) && same(picture.minY, bubble.minY))
        #expect(same(picture.width / picture.height, 1.5) || picture.height <= Control.photoHeight)
        // The second follows the first, and both end before the words.
        #expect(same(shot.minY, picture.maxY) && same(shot.width, bubble.width))
        #expect(shot.height <= max(Control.photoHeight, bubble.width) + 0.5)
        // The words keep a bubble's room under the picture and above the bubble's end, and start at its inset.
        #expect(same(words.minY, shot.maxY + Space.medium), "words at \(words.minY), pictures end \(shot.maxY)")
        #expect(same(words.maxY, bubble.maxY - Space.medium))
        #expect(same(words.minX, bubble.minX + Space.large))
    }
}
