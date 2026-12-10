import SwiftUI
import ZyxUI

/// The bar a message is written in, the same on the Mac and the iPhone: one floating glass card with what is
/// attached above, then the add button, the words and the send button on one line, by the words' last line. Each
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
                field
                    .frame(maxWidth: .infinity, minHeight: Control.field, alignment: .leading)
                send
            }
        }
        .padding(Space.small)
        .glassCard()
    }
}
