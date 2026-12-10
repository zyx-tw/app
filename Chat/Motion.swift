import SwiftUI

/// A gloss that sweeps across a label every 2 seconds while work goes on.
public struct Shimmer: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    public init(active: Bool) { self.active = active }

    public func body(content: Content) -> some View {
        if active && !still {
            TimelineView(.animation) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2
                content.overlay {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .white.opacity(0.85), location: 0.5),
                                           .init(color: .clear, location: 1)],
                                   startPoint: UnitPoint(x: phase * 3 - 1.5, y: 0.5),
                                   endPoint: UnitPoint(x: phase * 3 - 0.5, y: 0.5))
                        .mask(content)
                        .allowsHitTesting(false)
                }
            }
        } else {
            content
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
