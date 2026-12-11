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
    /// With its fill; without, only its shape and room, as a row that looks like a bubble when picked or pressed.
    let filled: Bool
    let content: Content

    public init(_ side: ChatSide, run: ChatRun = .alone, hit: Bool = false, filled: Bool = true,
                @ViewBuilder content: () -> Content) {
        self.side = side
        self.run = run
        self.hit = hit
        self.filled = filled
        self.content = content()
    }

    public var body: some View {
        content
            .padding(.horizontal, Space.large)
            .padding(.vertical, Space.medium)
            .background(filled ? Self.fill(side) : AnyShapeStyle(.clear), in: Self.shape(side, run: run))
            .contentShape(Self.shape(side, run: run))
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
    /// Puts a bubble on its side of the conversation, never wider than a readable line (`ChatMetrics.bubble`) nor
    /// the conversation less `ChatMetrics.farSide`.
    public func chatSide(_ side: ChatSide) -> some View {
        let edge: Alignment = side == .person ? .trailing : .leading
        return frame(maxWidth: ChatMetrics.bubble, alignment: edge)
            .frame(maxWidth: .infinity, alignment: edge)
            .padding(side == .person ? .leading : .trailing, ChatMetrics.farSide)
    }
}

/// The room under the last row of a conversation, above the composer, the same after every message. The view
/// scrolls to it, so the last bubble never sits on the field.
public struct ChatEnd: View {
    /// `ChatMetrics.end` unless given.
    let height: CGFloat?

    public init(height: CGFloat? = nil) { self.height = height }

    public var body: some View {
        Color.clear.frame(height: height ?? ChatMetrics.end).accessibilityHidden(true)
    }
}

/// Kilo's reaction to a message: the bare emoji on the bubble's top corner toward the middle of the conversation,
/// as a tapback in Messages, with no circle behind it (12-10, the owner). It pops in with a spring.
public struct ReactionBadge: View {
    let emoji: String

    public init(_ emoji: String) { self.emoji = emoji }

    public var body: some View {
        Text(emoji)
            .font(.title3)
            .layoutProbe("reaction")
            .accessibilityLabel("Kilo 回應 \(emoji)")
    }
}

extension View {
    /// A bubble with Kilo's reaction caught on its top corner toward the middle, the person's top-leading and
    /// Kilo's top-trailing, as a tapback in Messages: mostly outside, over the bubble's edge by a little
    /// (`ChatMetrics.reactionOut`), and whole. Room above it so the badge never sits on the row before.
    public func chatReaction(_ emoji: String?, on side: ChatSide = .person) -> some View {
        let out = ChatMetrics.reactionOut
        return overlay(alignment: side == .person ? .topLeading : .topTrailing) {
            if let emoji {
                ReactionBadge(emoji)
                    .alignmentGuide(.leading) { $0.width * out }
                    .alignmentGuide(.trailing) { $0[.trailing] - $0.width * out }
                    .alignmentGuide(.top) { $0.height * out }
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .padding(.top, emoji == nil ? 0 : ChatMetrics.reactionRoom)
        .animation(.spring(duration: 0.35, bounce: 0.45), value: emoji)
    }
}

extension ChatRun {
    /// A bubble's place in its run, from whether the bubble before it and the one after it are close on its side.
    public init(before: Bool, after: Bool) {
        self = switch (before, after) {
        case (false, false): .alone
        case (false, true): .first
        case (true, true): .middle
        case (true, false): .last
        }
    }
}
