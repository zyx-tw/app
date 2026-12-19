import AppKit
import Chat
import SwiftUI
import ZyxUI

extension EnvironmentValues {
    /// Reply in the menu of a text view inside a message (`CopyTextView`), which a right click there opens instead of
    /// the bubble's.
    @Entry var replyAction: (() -> Void)? = nil
}

/// A message that can be answered: a round reply button beside its bubble, toward the middle, while the pointer is on
/// the bubble or the button, and Reply in its menu, as Messages on the Mac has them. The hover is the row's own state,
/// so the other rows are not drawn again.
struct Replyable: ViewModifier {
    let side: ChatSide
    let reply: (() -> Void)?
    @State private var onBubble = false
    @State private var onButton = false
    /// Reached with Tab (full keyboard access): it shows as the pointer would show it.
    @FocusState private var focused: Bool

    private var shown: Bool { onBubble || onButton || focused }

    func body(content: Content) -> some View {
        if let reply {
            content
                .onHover { onBubble = $0 }
                .contextMenu { Button(QuoteWords.mac.action, systemImage: "arrowshape.turn.up.left", action: reply) }
                .environment(\.replyAction, reply)
                .overlay(alignment: side == .person ? .leading : .trailing) {
                    Button(QuoteWords.mac.action, systemImage: "arrowshape.turn.up.left", action: reply)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .help(QuoteWords.mac.action)
                        .onHover { onButton = $0 }
                        .focused($focused)
                        .fixedSize()
                        // Out beside the bubble, in the room toward the middle of the conversation.
                        .alignmentGuide(side == .person ? .leading : .trailing) { d in
                            side == .person ? d.width + Space.small : -Space.small
                        }
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .animation(.snappy(duration: 0.15), value: shown)
                }
        } else {
            content
        }
    }
}

extension View {
    /// A message that can be answered (`Replyable`); nil leaves the view as it is.
    func replyable(_ side: ChatSide, _ reply: (() -> Void)?) -> some View { modifier(Replyable(side: side, reply: reply)) }
}
