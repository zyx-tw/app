import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A gloss that sweeps across a label every 2 seconds while work goes on. The sweep is a Core Animation layer
/// animation masked by the label, run by the render server: a SwiftUI one redrew each frame on the main thread,
/// about 15% CPU on the Mac (12-10). None with Reduce Motion.
public struct Shimmer: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    public init(active: Bool) { self.active = active }

    public func body(content: Content) -> some View {
        content.overlay {
            if active && !still {
                Gloss().mask(content).allowsHitTesting(false)
            }
        }
    }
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

extension View {
    public func shimmer(_ active: Bool) -> some View { modifier(Shimmer(active: active)) }
}

/// zyx's mark as the icon of Claude's own work: still when done, blinking softly (a 1 second fade in and out)
/// while Claude works. A little taller than a capital of the font around it, centered on the capitals' middle.
/// The fade is a Core Animation layer animation, run by the system's render server: a SwiftUI repeating animation
/// redrew it on the main thread every frame, about 15% CPU on the Mac (12-10). Still with Reduce Motion.
public struct Mark: View {
    let busy: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    public init(busy: Bool) { self.busy = busy }

    public var body: some View {
        Text("M").hidden().overlay {
            GeometryReader { box in
                BlinkingMark(blinking: busy && !still, dark: scheme == .dark)
                    .aspectRatio(1, contentMode: .fit)
                    .scaleEffect(ChatMetrics.markScale)
                    // The line's box runs below the baseline: lift the mark to the capitals' middle.
                    .offset(y: -box.size.height * ChatMetrics.markLift)
                    .frame(width: box.size.width, height: box.size.height)
            }
        }
        .accessibilityHidden(true)
    }
}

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
