import SwiftUI

/// A gloss that sweeps across a label every 2 seconds while work goes on.
struct Shimmer: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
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
    func shimmer(_ active: Bool) -> some View { modifier(Shimmer(active: active)) }
}

/// Claude's reply as it is written. Pieces arrive in bursts; the text on screen catches up a few characters a frame,
/// faster the further behind it is, so it reads as a steady flow.
@available(macOS 26, *)
struct Streamed: View {
    let text: String
    let live: Bool
    @State private var shown: Int
    @State private var target: Int
    @State private var writing: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    init(text: String, live: Bool) {
        self.text = text
        self.live = live
        _shown = State(initialValue: live ? 0 : text.count)
        _target = State(initialValue: text.count)
        _writing = State(initialValue: live)
    }

    var body: some View {
        let catching = shown < text.count && !still
        Markdown(text: catching ? String(text.prefix(shown)) : text, trail: catching || live)
            .onChange(of: text.count) { target = text.count }
            .onChange(of: live) { writing = live }
            .task {
                guard writing else { return }
                while !Task.isCancelled {
                    if shown < target {
                        shown = min(target, shown + max(2, (target - shown) / 8))
                    } else if !writing {
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
    }
}

/// zyx's mark alone in the window while Desk reaches kilod: breathing in and out, not turning, since nothing works
/// yet. Still with Reduce Motion.
@available(macOS 26, *)
struct Breathing: View {
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(paused: still)) { context in
            let breath = still ? 1 : (1 + sin(context.date.timeIntervalSinceReferenceDate * 2)) / 2
            ZyxMark()
                .fill(.secondary)
                .frame(width: launchMark, height: launchMark)
                .opacity(0.35 + 0.65 * breath)
                .scaleEffect(0.94 + 0.06 * breath)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("Connecting")
    }
}

/// zyx's mark as the icon of Claude's own work: still when done, turning slowly and breathing while Claude works.
@available(macOS 26, *)
struct Mark: View {
    let busy: Bool
    @Environment(\.textSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(paused: !busy || still)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZyxMark()
                .fill(.secondary)
                .frame(width: textSize, height: textSize)
                .rotationEffect(.degrees(busy && !still ? (t * 60).truncatingRemainder(dividingBy: 360) : 0))
                .scaleEffect(busy && !still ? 0.9 + 0.1 * sin(t * 3) : 1)
        }
    }
}
