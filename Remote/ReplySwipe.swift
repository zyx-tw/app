import SwiftUI
import UIKit
import ZyxUI

/// A swipe to the right on a message starts a reply to it, as in Messages: the bubble follows the finger a little,
/// the reply arrow fades in on its leading side, and past `reach` a light tap says letting go replies. A drag that
/// starts on a message is the message's, so the sidebar's drag to the right waits (`active`).
struct ReplySwipe: ViewModifier {
    let reply: (() -> Void)?
    @State private var shift: CGFloat = 0
    /// Whether the drag under way is a swipe to the right; nil until its direction is known.
    @State private var sideways: Bool?
    @State private var armed = false

    /// How far the bubble moves at most, and where letting go replies.
    static let most: CGFloat = 72
    static let reach: CGFloat = 56
    /// True while a message is being swiped: the screen's drag that opens the sidebar leaves it alone.
    @MainActor static var active = false

    func body(content: Content) -> some View {
        if !UserDefaults.standard.bool(forKey: "noReplySwipe"), let reply {
            content
                .offset(x: shift)
                .background(alignment: .leading) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .foregroundStyle(.secondary)
                        .opacity(Double(min(1, shift / Self.reach)))
                        .offset(x: shift - Space.section - Space.small)
                        .accessibilityHidden(true)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 16)
                        .onChanged { drag in
                            let x = drag.translation.width, y = drag.translation.height
                            if sideways == nil, abs(x) > 8 || abs(y) > 8 { sideways = x > 0 && abs(x) > abs(y) * 1.5 }
                            guard sideways == true else { return }
                            Self.active = true
                            shift = min(Self.most, max(0, x) * 0.6)
                            if !armed, shift >= Self.reach {
                                armed = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } else if armed, shift < Self.reach {
                                armed = false
                            }
                        }
                        .onEnded { _ in
                            if sideways == true, armed { reply() }
                            sideways = nil
                            armed = false
                            Self.active = false
                            withAnimation(.snappy) { shift = 0 }
                        }
                )
        } else {
            content
        }
    }
}

extension View {
    /// A swipe to the right starts a reply (`ReplySwipe`); nil leaves the view as it is.
    func replySwipe(_ reply: (() -> Void)?) -> some View { modifier(ReplySwipe(reply: reply)) }
}
