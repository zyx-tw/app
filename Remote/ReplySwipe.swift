import SwiftUI
import UIKit
import ZyxUI

/// A swipe to the right on a message starts a reply to it, as in Messages: the bubble follows the finger a little,
/// the reply arrow fades in on its leading side, and past `reach` a light tap says letting go replies. A drag that
/// starts on a message is the message's, so the sidebar's drag to the right waits (`active`).
struct ReplySwipe: ViewModifier {
    let reply: (() -> Void)?
    @State private var shift: CGFloat = 0
    @State private var armed = false

    /// How far the bubble moves at most, and where letting go replies.
    static let most: CGFloat = 72
    static let reach: CGFloat = 56
    /// True while a message is being swiped: the screen's drag that opens the sidebar leaves it alone.
    @MainActor static var active = false

    func body(content: Content) -> some View {
        if let reply {
            content
                .offset(x: shift)
                .background(alignment: .leading) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .foregroundStyle(.secondary)
                        .opacity(Double(min(1, shift / Self.reach)))
                        .offset(x: shift - Space.section - Space.small)
                        .accessibilityHidden(true)
                }
                // A UIKit pan that begins only for a swipe to the right: a SwiftUI drag on every row, even a
                // simultaneous one, held back the conversation's own scroll up and down (issue #399).
                .gesture(ReplyPan(changed: { x in
                    Self.active = true
                    shift = min(Self.most, max(0, x) * 0.6)
                    if !armed, shift >= Self.reach {
                        armed = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } else if armed, shift < Self.reach {
                        armed = false
                    }
                }, ended: {
                    if armed { reply() }
                    armed = false
                    Self.active = false
                    withAnimation(.snappy) { shift = 0 }
                }))
        } else {
            content
        }
    }
}

/// The pan behind `ReplySwipe`. It begins only when the finger moves mostly to the right, so a drag up or down
/// never starts it and stays the scroll view's.
private struct ReplyPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed: changed(pan.translation(in: pan.view).x)
        case .ended, .cancelled, .failed: ended()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Where the finger came down, in the window's space.
        private var start: CGPoint?

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            start = touch.location(in: nil)
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            // A drag that starts on a table or code that scrolls sideways is the block's (issue #445).
            if let start, MainActor.assumeIsolated({ SideScroll.holds(start) }) { return false }
            let v = pan.velocity(in: pan.view), t = pan.translation(in: pan.view)
            let x = abs(v.x) > abs(t.x) ? v.x : t.x, y = abs(v.y) > abs(t.y) ? v.y : t.y
            return x > 0 && abs(x) > abs(y) * 1.5
        }

        // The screen's drag that opens the sidebar still hears the swipe; it leaves it alone while `active`.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

extension View {
    /// A swipe to the right starts a reply (`ReplySwipe`); nil leaves the view as it is.
    func replySwipe(_ reply: (() -> Void)?) -> some View { modifier(ReplySwipe(reply: reply)) }
}
