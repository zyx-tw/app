import SwiftUI

/// The newest characters of a streamed reply fade in: each glyph's opacity grows with its distance from the end.
@available(macOS 26, *)
struct Trail: TextRenderer {
    /// How many characters the fade spans.
    var length: Double = 14

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let total = layout.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
        var index = 0
        for line in layout {
            for run in line {
                for slice in run {
                    var copy = context
                    copy.opacity = min(1, Double(total - index) / length)
                    copy.draw(slice)
                    index += 1
                }
            }
        }
    }
}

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
