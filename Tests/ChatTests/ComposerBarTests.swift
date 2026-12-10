import SwiftUI
import Testing
import ZyxUI
@testable import Chat

/// The one-line composer holds its round button with the same room above, at the side and below: the button is as
/// tall as the words' row, and the bar is the button and its inset on each side (`ChatMetrics`).
@MainActor @Test func theOneLineBarHoldsItsButtonWithEqualInsets() throws {
    let button = ImageRenderer(content: RoundButton(systemImage: "arrow.up", label: "Send", filled: true) {}).nsImage
    let side = try #require(button?.size)
    #expect(side.height == ChatMetrics.send(.mac), "the send button is \(side) on the Mac")

    let bar = ComposerBar {
        EmptyView()
    } add: {
        EmptyView()
    } field: {
        Text("one line").font(.body)
    } send: {
        RoundButton(systemImage: "arrow.up", label: "Send", filled: true) {}
    }
    .frame(width: 600)
    let size = try #require(ImageRenderer(content: bar).nsImage?.size)
    #expect(size.height == ChatMetrics.composerEmpty(.mac), "the empty bar is \(size.height) tall")
    // Bottom-aligned in a row as tall as itself, the button's room above and below is the bar's inset, as at its side.
    let above = (size.height - side.height) / 2
    #expect(above == ChatMetrics.composerInset(.mac))
}

/// The table of sizes per platform: the iPad takes the Mac's.
@MainActor @Test func theEmptyBarIsAButtonAndItsInsets() {
    #expect(ChatMetrics.composerEmpty(.phone) == 56)
    #expect(ChatMetrics.composerEmpty(.pad) == 44)
    #expect(ChatMetrics.composerEmpty(.mac) == 44)
}
