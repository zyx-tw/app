import SwiftUI
import ZyxUI

/// A picture that is its own bubble: as big as the picture in proportion, inside `Control.photoWidth` by
/// `Control.photoHeight`, filled edge to edge and cut by the bubble's corners, with no room and no fill around it.
/// A tall screenshot is as tall as the cap, and as narrow as it is in proportion.
public enum PhotoBubble {
    /// The size a picture of `size` takes, in proportion, inside the cap.
    public static func fit(_ size: CGSize, width: CGFloat = Control.photoWidth, height: CGFloat = Control.photoHeight) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: width, height: height) }
        let scale = min(width / size.width, height / size.height, 1)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}

public extension ChatRun {
    /// The place of one of `count` bubbles of a message in a run that is `self` as a whole: a message of pictures
    /// and words reads as one run, joined to the bubbles around it as the message is.
    func part(_ index: Int, of count: Int) -> ChatRun {
        guard count > 1 else { return self }
        let opensRun = self == .alone || self == .first
        let closesRun = self == .alone || self == .last
        if index == 0 { return opensRun ? .first : .middle }
        if index == count - 1 { return closesRun ? .last : .middle }
        return .middle
    }
}

/// A message of pictures and words as one bubble, as Messages shows it: the pictures on top, each as wide as the
/// bubble and cut by its corners, then the words with a bubble's room. The bubble is as wide as its widest picture
/// in proportion (`PhotoBubble.fit`), or as its words, up to a readable line; a picture wider than its own size is
/// filled and cut, never stretched.
public struct PhotoMessage<Picture: View, Words: View>: View {
    let side: ChatSide
    let run: ChatRun
    let hit: Bool
    /// Each picture's width over its height, in order.
    let aspects: [CGFloat]
    /// The picture at an index, filled: the bubble holds it to its room.
    let picture: (Int) -> Picture
    let words: Words

    public init(_ side: ChatSide, run: ChatRun = .alone, hit: Bool = false, aspects: [CGFloat],
                @ViewBuilder picture: @escaping (Int) -> Picture, @ViewBuilder words: () -> Words) {
        self.side = side
        self.run = run
        self.hit = hit
        self.aspects = aspects
        self.picture = picture
        self.words = words()
    }

    public var body: some View {
        let shape = ChatBubble<EmptyView>.shape(side, run: run)
        PhotoMessageLayout(aspects: aspects, most: ChatMetrics.bubble) {
            ForEach(aspects.indices, id: \.self) { index in
                // Held to the room it is given: a filled picture is bigger than its frame and would run over the words.
                Color.clear
                    .overlay { picture(index) }
                    .clipped()
                    .layoutProbe("photo.picture")
            }
            words
                .layoutProbe("photo.words")
                .padding(.horizontal, Space.large)
                .padding(.vertical, Space.medium)
        }
        .background(ChatBubble<EmptyView>.fill(side), in: shape)
        .clipShape(shape)
        .contentShape(shape)
        .overlay { if hit { shape.strokeBorder(Color.accentColor, lineWidth: Space.hairline) } }
        .layoutProbe("photo.bubble")
    }
}

public extension PhotoMessage where Words == EmptyView {
    init(_ side: ChatSide, run: ChatRun = .alone, hit: Bool = false, aspects: [CGFloat],
         @ViewBuilder picture: @escaping (Int) -> Picture) {
        self.init(side, run: run, hit: hit, aspects: aspects, picture: picture) { EmptyView() }
    }
}

/// Lays out `PhotoMessage`: the first `aspects.count` views are pictures, the one after them, if any, the words.
struct PhotoMessageLayout: Layout {
    let aspects: [CGFloat]
    /// The widest a bubble is (`ChatMetrics.bubble`).
    let most: CGFloat

    /// The bubble's width, and each picture's height at it.
    private func measure(_ proposal: ProposedViewSize, _ views: Subviews) -> (width: CGFloat, heights: [CGFloat], words: CGFloat) {
        let most = min(proposal.width ?? self.most, self.most)
        let pictures = aspects.map { PhotoBubble.fit(CGSize(width: $0 * Control.photoHeight, height: Control.photoHeight)).width }
        let wordsView = views.count > aspects.count ? views[aspects.count] : nil
        let ideal = wordsView.map { $0.sizeThatFits(.unspecified).width } ?? 0
        let width = min(most, max(pictures.max() ?? 0, ideal))
        // A picture as wide as the bubble, as tall as its proportion says, up to the cap or the bubble's width.
        let heights = aspects.map { min(width / max($0, 0.01), max(Control.photoHeight, width)) }
        let words = wordsView.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height } ?? 0
        return (width, heights, words)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let m = measure(proposal, subviews)
        return CGSize(width: m.width, height: m.heights.reduce(0, +) + m.words)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let m = measure(proposal, subviews)
        var y = bounds.minY
        for (index, view) in subviews.enumerated() {
            let height = index < m.heights.count ? m.heights[index] : m.words
            view.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: m.width, height: height))
            y += height
        }
    }
}
