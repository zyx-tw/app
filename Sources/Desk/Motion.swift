import Chat
import SwiftUI

/// Claude's reply as it is written. Pieces arrive in bursts; the text on screen catches up a few characters a frame,
/// faster the further behind it is, so it reads as a steady flow.
@available(macOS 26, *)
struct Streamed: View {
    /// How often the letters catch up, in milliseconds. Each step redraws the reply, so 16 (every frame) kept the
    /// Mac at about 28% CPU while a reply streamed; 33 at 23, 100 at 14 (#207, 3 runs each).
    static let tick = Int(ProcessInfo.processInfo.environment["ZYX_DESK_TICK"] ?? "") ?? 48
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
                        // As far each tick as 16 ms ticks would go in the same time, so the letters keep their pace.
                        let ticks = Self.tick / 16
                        shown = min(target, shown + ticks * max(2, (target - shown) / 8))
                    } else if !writing {
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(Self.tick))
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
