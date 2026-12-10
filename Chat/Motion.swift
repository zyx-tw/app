import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A gloss that sweeps across a label every 2 seconds while work goes on. The sweep is one repeating animation of
/// the gloss's offset, not a redraw each frame, so the conversation around it stays still. None with Reduce Motion.
public struct Shimmer: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var swept = false

    public init(active: Bool) { self.active = active }

    private var sweeping: Bool { active && !still }

    public func body(content: Content) -> some View {
        content.overlay {
            if sweeping {
                GeometryReader { box in
                    LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: box.size.width)
                        .offset(x: swept ? box.size.width : -box.size.width)
                        .animation(.linear(duration: 2).repeatForever(autoreverses: false), value: swept)
                }
                .mask(content)
                .allowsHitTesting(false)
                .onAppear { swept = true }
                .onDisappear { swept = false }
            }
        }
    }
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
