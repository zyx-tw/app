import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The platform halves of the conversation's motion (`Mark`, `Shimmer`): Core Animation layers in an AppKit or UIKit
// view, so the render server runs the animation and SwiftUI redraws nothing each frame.

#if os(macOS)
typealias PlatformView = NSView
typealias PlatformRepresentable = NSViewRepresentable
#else
typealias PlatformView = UIView
typealias PlatformRepresentable = UIViewRepresentable
#endif

/// The mark as a shape layer whose opacity the render server animates.
final class BlinkLayerView: PlatformView {
    let shape = CAShapeLayer()
    var blinking = false { didSet { if blinking != oldValue { blink() } } }
    var dark = true { didSet { shape.fillColor = Self.ink(dark) } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        layer?.addSublayer(shape)
        #else
        isUserInteractionEnabled = false
        layer.addSublayer(shape)
        #endif
        shape.fillColor = Self.ink(dark)
    }

    required init?(coder: NSCoder) { nil }

    /// The secondary label's gray.
    static func ink(_ dark: Bool) -> CGColor {
        dark ? CGColor(gray: 1, alpha: 0.55) : CGColor(gray: 0, alpha: 0.5)
    }

    private func place() {
        shape.frame = bounds
        shape.path = ZyxMark().path(in: bounds).cgPath
    }

    #if os(macOS)
    // y runs down, as in SwiftUI, so the mark's path needs no flip.
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); place() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); place() }
    #endif

    private func blink() {
        shape.removeAnimation(forKey: "blink")
        guard blinking else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0.3
        fade.duration = 0.5
        fade.autoreverses = true
        fade.repeatCount = .infinity
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.isRemovedOnCompletion = false
        shape.add(fade, forKey: "blink")
    }
}

struct BlinkingMark: PlatformRepresentable {
    let blinking: Bool
    let dark: Bool

    #if os(macOS)
    func makeNSView(context: Context) -> BlinkLayerView { BlinkLayerView(frame: .zero) }
    func updateNSView(_ view: BlinkLayerView, context: Context) { view.dark = dark; view.blinking = blinking }
    #else
    func makeUIView(context: Context) -> BlinkLayerView { BlinkLayerView(frame: .zero) }
    func updateUIView(_ view: BlinkLayerView, context: Context) { view.dark = dark; view.blinking = blinking }
    #endif
}

/// A band of white light that crosses its view every 2 seconds.
final class GlossView: PlatformView {
    let band = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        band.colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 0.85), CGColor(gray: 1, alpha: 0)]
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        #if os(macOS)
        wantsLayer = true
        layer?.addSublayer(band)
        layer?.masksToBounds = true
        #else
        isUserInteractionEnabled = false
        layer.addSublayer(band)
        layer.masksToBounds = true
        #endif
    }

    required init?(coder: NSCoder) { nil }

    private func place() {
        band.frame = CGRect(x: -bounds.width, y: 0, width: bounds.width, height: bounds.height)
        band.removeAnimation(forKey: "sweep")
        guard bounds.width > 0 else { return }
        let sweep = CABasicAnimation(keyPath: "transform.translation.x")
        sweep.fromValue = 0
        sweep.toValue = bounds.width * 2
        sweep.duration = 2
        sweep.repeatCount = .infinity
        sweep.isRemovedOnCompletion = false
        band.add(sweep, forKey: "sweep")
    }

    #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); place() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); place() }
    #endif
}

struct Gloss: PlatformRepresentable {
    #if os(macOS)
    func makeNSView(context: Context) -> GlossView { GlossView(frame: .zero) }
    func updateNSView(_ view: GlossView, context: Context) {}
    #else
    func makeUIView(context: Context) -> GlossView { GlossView(frame: .zero) }
    func updateUIView(_ view: GlossView, context: Context) {}
    #endif
}

/// A character's frames as one layer whose contents the render server steps through: the app draws nothing per
/// frame. Pixel art keeps its hard edges. Still when it may not move (Reduce Motion, the app in the background): its
/// first frame.
final class SpriteLayerView: PlatformView {
    let sprite = CALayer()
    private var shown: [CGImage] = []
    private var delays: [Double] = []
    private var moving = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        layer?.addSublayer(sprite)
        #else
        isUserInteractionEnabled = false
        layer.addSublayer(sprite)
        #endif
        sprite.contentsGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { nil }

    #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); sprite.frame = bounds }
    #else
    override func layoutSubviews() { super.layoutSubviews(); sprite.frame = bounds }
    #endif

    func show(_ images: [CGImage], delays: [Double], pixel: Bool, moving: Bool) {
        let filter: CALayerContentsFilter = pixel ? .nearest : .trilinear
        sprite.magnificationFilter = filter
        sprite.minificationFilter = pixel ? .nearest : .trilinear
        let moves = moving && images.count > 1
        guard images != shown || moves != self.moving || delays != self.delays else { return }
        shown = images
        self.delays = delays
        self.moving = moves
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.removeAnimation(forKey: "frames")
        sprite.contents = images.first
        CATransaction.commit()
        guard moves else { return }
        let total = delays.reduce(0, +)
        var times: [NSNumber] = []
        var elapsed = 0.0
        for delay in delays {
            times.append(NSNumber(value: elapsed / total))
            elapsed += delay
        }
        let frames = CAKeyframeAnimation(keyPath: "contents")
        frames.values = images
        frames.keyTimes = times
        frames.calculationMode = .discrete
        frames.duration = total
        frames.repeatCount = .infinity
        frames.isRemovedOnCompletion = false
        sprite.add(frames, forKey: "frames")
    }
}

struct SpriteFrames: PlatformRepresentable {
    let images: [CGImage]
    let delays: [Double]
    let pixel: Bool
    let moving: Bool

    #if os(macOS)
    func makeNSView(context: Context) -> SpriteLayerView { SpriteLayerView(frame: .zero) }
    func updateNSView(_ view: SpriteLayerView, context: Context) { view.show(images, delays: delays, pixel: pixel, moving: moving) }
    #else
    func makeUIView(context: Context) -> SpriteLayerView { SpriteLayerView(frame: .zero) }
    func updateUIView(_ view: SpriteLayerView, context: Context) { view.show(images, delays: delays, pixel: pixel, moving: moving) }
    #endif
}
