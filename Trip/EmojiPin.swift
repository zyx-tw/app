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
        Sticker(emoji: emoji, size: largest)
            .scaleEffect(size / largest)
            .frame(width: Sticker.side(size), height: Sticker.side(size))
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

/// The emoji with its white outline, at one size. Its own view, so the pin's growth does not redraw it.
private struct Sticker: View {
    let emoji: String
    let size: CGFloat

    static func outline(_ size: CGFloat) -> CGFloat { max(2, size / 10) }
    static func side(_ size: CGFloat) -> CGFloat { size + outline(size) * 2 + 8 }

    var body: some View {
        Canvas { context, canvas in
            let glyph = context.resolve(Text(emoji).font(.system(size: size)))
            let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            // The emoji, turned white, stamped around a small circle: its own shape grown evenly by the radius,
            // keeping its corners, where a blur would round it into a blob. No threshold: each stamp keeps the
            // glyph's soft edge, so the outline stays smooth. Alpha is doubled so faint edge pixels add up to white.
            let r = Self.outline(size)
            var white = ColorMatrix()
            white.r1 = 0; white.r5 = 1
            white.g2 = 0; white.g5 = 1
            white.b3 = 0; white.b5 = 1
            white.a4 = 2
            var ring = context
            ring.addFilter(.colorMatrix(white))
            ring.drawLayer { layer in
                for k in 0..<32 {
                    let a = Double(k) / 32 * 2 * .pi
                    layer.draw(glyph, at: CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a)))
                }
            }
            context.draw(glyph, at: center)
        }
        .frame(width: Self.side(size), height: Self.side(size))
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
