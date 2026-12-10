import SwiftUI
import ZyxUI

/// The bar a message is written in, the same on the Mac and the iPhone: one floating glass card with what is
/// attached above, then the add button, the words and the send button on one line, by the words' last line. Its sizes
/// are per platform (`ChatMetrics.send`, `composerInset`). Each
/// platform brings its own field, since a text view is drawn by AppKit or UIKit.
public struct ComposerBar<Attached: View, Add: View, Field: View, Send: View>: View {
    let attached: Attached
    let add: Add
    let field: Field
    let send: Send

    public init(@ViewBuilder attached: () -> Attached, @ViewBuilder add: () -> Add, @ViewBuilder field: () -> Field,
                @ViewBuilder send: () -> Send) {
        self.attached = attached()
        self.add = add()
        self.field = field()
        self.send = send()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            attached
            HStack(alignment: .bottom, spacing: Space.small) {
                add
                // As tall as a button at least, so a one-line bar holds its buttons with the same room on every side;
                // taller, the buttons stay at the bottom with that room.
                field
                    .frame(maxWidth: .infinity, minHeight: ChatMetrics.send, alignment: .leading)
                send
            }
        }
        // The round buttons' size: on the phone large enough for a finger, 44 points, as the corner button.
        .controlSize(ChatMetrics.composerControlSize)
        .padding(ChatMetrics.composerInset)
        .glassCard()
    }
}
