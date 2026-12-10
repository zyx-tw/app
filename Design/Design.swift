// The spaces, corners and glass every screen shares live in ZyxUI (zyx-tw/ui,
// swift/Sources/ZyxUI/Tokens.swift), with the same names they had here:
// `Space`, `Corner`, `Control`, `.card`, `glassCard()`, `glass(corner:)`.
// Every target that compiles this folder sees them without its own import.
@_exported import ZyxUI
import SwiftUI

extension View {
    /// A bar at the bottom of a screen, as far from the screen's edges as the conversation's composer: the sidebar's
    /// new tab button sits on the composer's bottom and right edges, so the two screens line up as one fades in.
    func bottomBar() -> some View {
        padding(.horizontal, Space.edge).padding(.bottom, Space.small)
    }
}

/// The round glass button of a screen's corner, as tall as a bar button (44 points).
struct CornerButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(title)
    }
}
