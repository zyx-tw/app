import SwiftUI
import ZyxUI

/// Who wrote a bubble: the person, on the right, or Claude (Kilo), on the left.
public enum ChatSide: Sendable {
    case person, claude
}

/// Where a bubble sits in a run of bubbles from one side, which shapes its corners.
public enum ChatRun: Sendable {
    case alone, first, middle, last
}

/// A bubble of the conversation, the same on the Mac and the iPhone: the words as far from the edges as `Space.large`
/// at the sides and `Space.medium` above and below, the person's a light blue wash and Claude's gray.
public struct ChatBubble<Content: View>: View {
    let side: ChatSide
    let run: ChatRun
    /// Outlined in the accent color: the bubble a find landed on.
    let hit: Bool
    let content: Content

    public init(_ side: ChatSide, run: ChatRun = .alone, hit: Bool = false, @ViewBuilder content: () -> Content) {
        self.side = side
        self.run = run
        self.hit = hit
        self.content = content()
    }

    public var body: some View {
        content
            .padding(.horizontal, Space.large)
            .padding(.vertical, Space.medium)
            .background(Self.fill(side), in: Self.shape(side, run: run))
            .overlay { if hit { Self.shape(side, run: run).strokeBorder(Color.accentColor, lineWidth: 2) } }
    }

    public static func fill(_ side: ChatSide) -> AnyShapeStyle {
        side == .person ? AnyShapeStyle(Color.blue.opacity(0.16)) : AnyShapeStyle(.fill.tertiary)
    }

    /// The bubble's outline. A bubble alone has `Corner.bubble` all round; in a run, the corners that face the
    /// neighbouring bubble on its own side are `Corner.inner`, as in Messages.
    public static func shape(_ side: ChatSide, run: ChatRun = .alone) -> UnevenRoundedRectangle {
        let big = Corner.bubble, small = Corner.inner
        let top = run == .middle || run == .last ? small : big
        let bottom = run == .middle || run == .first ? small : big
        return side == .person
            ? UnevenRoundedRectangle(topLeadingRadius: big, bottomLeadingRadius: big, bottomTrailingRadius: bottom,
                                     topTrailingRadius: top, style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: big,
                                     topTrailingRadius: big, style: .continuous)
    }
}

extension View {
    /// Puts a bubble on its side of the conversation, never wider than the conversation less `Space.wide`.
    public func chatSide(_ side: ChatSide) -> some View {
        frame(maxWidth: .infinity, alignment: side == .person ? .trailing : .leading)
            .padding(side == .person ? .leading : .trailing, Space.wide)
    }
}
