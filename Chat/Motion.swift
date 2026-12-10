import SwiftUI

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

extension View {
    public func shimmer(_ active: Bool) -> some View { modifier(Shimmer(active: active)) }
}

/// zyx's mark as the icon of Claude's own work: still when done, blinking softly (a 1 second fade in and out)
/// while Claude works. As tall as a bold check of the font around it, centered where the check is.
/// The fade is a Core Animation layer animation, run by the system's render server: a SwiftUI repeating animation
/// redrew it on the main thread every frame, about 15% CPU on the Mac (12-10). Still with Reduce Motion.
public struct Mark: View {
    let busy: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    public init(busy: Bool) { self.busy = busy }

    public var body: some View {
        // Sized by a bold check at the same font, hidden: the drawn star is as tall as the checks beside it in any
        // font, and its centre is theirs, the capitals' middle (12-10: sized by an "M" it was too small on the Mac,
        // too big in the system font, and sat high).
        Image(systemName: "checkmark").fontWeight(.bold).contentTransition(.symbolEffect(.replace)).hidden().overlay {
            GeometryReader { box in
                let side = box.size.height / ZyxMark.visibleHeight
                BlinkingMark(blinking: busy && !still, dark: scheme == .dark)
                    .frame(width: side, height: side)
                    .layoutProbe("status.icon")
                    .frame(width: box.size.width, height: box.size.height)
            }
        }
        .accessibilityHidden(true)
    }
}
