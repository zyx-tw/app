import SwiftUI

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
/// while Claude works. A little taller than a capital of the font around it, centered on the line. A leaf of its
/// own: the fade is a repeating animation of its opacity alone, so the conversation around it is never redrawn.
/// Still with Reduce Motion.
public struct Mark: View {
    let busy: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var dim = false

    public init(busy: Bool) { self.busy = busy }

    private var blinking: Bool { busy && !still }

    public var body: some View {
        Text("M").hidden().overlay {
            GeometryReader { box in
                ZyxMark()
                    .fill(.secondary)
                    .aspectRatio(1, contentMode: .fit)
                    .scaleEffect(ChatMetrics.markScale)
                    // The line's box runs below the baseline: lift the mark to the capitals' middle.
                    .offset(y: -box.size.height * ChatMetrics.markLift)
                    .frame(width: box.size.width, height: box.size.height)
            }
            .opacity(blinking && dim ? 0.3 : 1)
            .animation(blinking ? .easeInOut(duration: 0.5).repeatForever(autoreverses: true) : .default, value: dim)
        }
        .onAppear { dim = blinking }
        .onChange(of: blinking) { _, now in dim = now }
        .onDisappear { dim = false }
        .accessibilityHidden(true)
    }
}
