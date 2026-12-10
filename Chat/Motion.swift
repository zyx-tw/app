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

/// zyx's mark as the icon of Claude's own work: still when done, turning slowly and breathing while Claude works.
/// As tall as a capital of the font around it.
public struct Mark: View {
    let busy: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    public init(busy: Bool) { self.busy = busy }

    public var body: some View {
        Text("M").hidden().overlay {
            TimelineView(.animation(paused: !busy || still)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                ZyxMark()
                    .fill(.secondary)
                    .aspectRatio(1, contentMode: .fit)
                    .rotationEffect(.degrees(busy && !still ? (t * 60).truncatingRemainder(dividingBy: 360) : 0))
                    .scaleEffect(busy && !still ? 0.9 + 0.1 * sin(t * 3) : 1)
            }
        }
        .accessibilityHidden(true)
    }
}
