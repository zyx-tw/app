import SwiftUI

/// An emoji with a smooth white outline around its shape, like a sticker: trip.zyx.tw's map pins (`EmojiPin`) and the
/// Life page's places (`LifeMap`) are drawn with it. One size; a pin that grows scales it, so it is not redrawn.
public struct EmojiSticker: View {
    let emoji: String
    let size: CGFloat

    public init(emoji: String, size: CGFloat) {
        self.emoji = emoji
        self.size = size
    }

    public static func outline(_ size: CGFloat) -> CGFloat { max(2, size / 10) }
    public static func side(_ size: CGFloat) -> CGFloat { size + outline(size) * 2 + 8 }

    public var body: some View {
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
