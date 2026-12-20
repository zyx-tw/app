import SwiftUI

/// A map pin drawn as the place's emoji with a smooth white outline around its shape, like a sticker.
struct EmojiPin: View, Animatable {
    let emoji: String
    /// 0 for a resting pin, 1 for the place whose card is centered; in between mid-swipe.
    var grow: Double
    /// The emoji's size at rest.
    var base: CGFloat = 28
    /// How many places share this spot; a badge shows the count past 1.
    var count = 1
    /// A place here has a warning: a small sign shows on the pin.
    var warned = false

    nonisolated var animatableData: Double {
        get { grow }
        set { grow = newValue }
    }

    private var size: CGFloat { base * (1 + 0.5 * grow) }
    /// The size of a fully grown pin.
    private var largest: CGFloat { base * 1.5 }

    var body: some View {
        // Drawn once at its largest and scaled down, so a swipe changes a transform, not 33 glyphs a frame.
        // Scaling down keeps the emoji and outline sharp.
        EmojiSticker(emoji: emoji, size: largest)
            .scaleEffect(size / largest)
            .frame(width: EmojiSticker.side(size), height: EmojiSticker.side(size))
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            .overlay(alignment: .topTrailing) {
                if count > 1 {
                    Text("\(count)")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(.black.opacity(0.75), in: .capsule)
                        .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                }
            }
            .overlay(alignment: .topLeading) {
                if warned {
                    Text("⚠️")
                        .font(.system(size: 13))
                        .accessibilityLabel("有警告")
                }
            }
            .contentShape(.rect)
    }
}

#Preview {
    HStack(spacing: Space.section) {
        EmojiPin(emoji: "🍜", grow: 0)
        EmojiPin(emoji: "🥩", grow: 0, warned: true)
        EmojiPin(emoji: "🏨", grow: 1)
        EmojiPin(emoji: "✈️", grow: 0, count: 2)
        EmojiPin(emoji: "🚇", grow: 0, base: 20)
    }
    .padding(Space.wide)
    .background(.gray)
}
