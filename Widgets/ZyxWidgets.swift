import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ZyxWidgets: WidgetBundle {
    var body: some Widget {
        SessionsActivity()
    }
}

/// The Mac's sessions on the Lock Screen and in the Dynamic Island, those waiting first.
struct SessionsActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionsAttributes.self) { context in
            // Every session, always: the one that just finished stays in its place, marked Done.
            Rows(state: context.state)
                .padding(Space.card)
            .widgetURL(RemoteActivity.link(to: Self.first(context.state)))
        } dynamicIsland: { context in
            DynamicIsland {
                // The session that just finished or began to wait, alone: its name on the left and its state on
                // the right, beside the camera, where the island centers them.
                DynamicIslandExpandedRegion(.leading) {
                    if let latest = context.state.latest {
                        Text(latest.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(latest.state == .waiting ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                            .lineLimit(1)
                            .padding(.leading, Space.small)
                            .frame(maxHeight: .infinity)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let latest = context.state.latest {
                        Text(latest.state == .waiting ? "Needs you" : "Done")
                            .font(.caption)
                            .foregroundStyle(latest.state == .waiting ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .padding(.trailing, Space.small)
                            .frame(maxHeight: .infinity)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // Otherwise every session, clear of the island's rounded bottom corners.
                    if context.state.latest == nil {
                        Rows(state: context.state, spacing: Space.small)
                            .padding(.horizontal, Space.small)
                            .padding(.bottom, Space.medium)
                    }
                }
            } compactLeading: {
                // A little room from the island's rounded ends.
                Mark(state: context.state).padding(.leading, Space.small)
            } compactTrailing: {
                Text(Self.count(context.state)).monospacedDigit().padding(.trailing, Space.small)
            } minimal: {
                Mark(state: context.state)
            }
            // A tap opens the session shown alone, else the first row's: a waiting one when any waits.
            .widgetURL(RemoteActivity.link(to: Self.first(context.state)))
        }
    }

    static func first(_ state: RemoteActivity) -> String? {
        state.latest?.name ?? state.rows.first?.name
    }

    /// How many wait, or else how many work.
    static func count(_ state: RemoteActivity) -> String {
        String(state.waiting > 0 ? state.waiting : state.rows.filter { $0.state == .working }.count)
    }
}

/// The island's own sign: orange while a session waits.
private struct Mark: View {
    let state: RemoteActivity

    var body: some View {
        Image(systemName: state.waiting > 0 ? "exclamationmark.circle.fill" : "terminal")
            .foregroundStyle(state.waiting > 0 ? .orange : .primary)
    }
}

/// One line per session: those waiting first, then the one that just finished, then those working, then the idle
/// ones, each with its state on the right. A working title has a light passing over it; an idle one is dimmed.
private struct Rows: View {
    let state: RemoteActivity
    var spacing = Space.medium

    /// Whether this row is the session that just finished: it stays bright, marked Done, until it moves on.
    private func done(_ row: RemoteActivity.Row) -> Bool {
        row.state == .idle && state.latest?.state == .idle && state.latest?.name == row.name
    }

    private func rank(_ row: RemoteActivity.Row) -> Int {
        if done(row) { return 1 }
        switch row.state {
        case .waiting: return 0
        case .working: return 2
        case .idle: return 3
        }
    }

    var body: some View {
        let rows = state.rows.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(rows, id: \.offset) { _, row in
                // Each row opens its own conversation.
                Link(destination: RemoteActivity.link(to: row.name)) {
                    HStack(spacing: Space.medium) {
                        Group {
                            if row.state == .working {
                                Shimmer(text: row.name)
                            } else {
                                Text(row.name)
                                    .foregroundStyle(row.state == .waiting ? AnyShapeStyle(.orange)
                                        : done(row) ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                            }
                        }
                        .font(.subheadline.weight(row.state == .waiting || done(row) ? .semibold : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(done(row) ? "Done" : Self.label(row.state))
                            .font(.caption)
                            .foregroundStyle(row.state == .waiting ? AnyShapeStyle(.orange)
                                : done(row) || row.state == .working ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    }
                }
            }
        }
    }

    private static func label(_ state: RemoteActivity.State) -> String {
        switch state {
        case .waiting: "Needs you"
        case .working: "Working"
        case .idle: "Idle"
        }
    }
}

/// A title with a band of light that passes over it from left to right, again and again.
private struct Shimmer: View {
    let text: String

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .overlay {
                Text(text)
                    .foregroundStyle(.primary)
                    .mask {
                        PhaseAnimator([false, true]) { moved in
                            LinearGradient(colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 80)
                                .frame(maxWidth: .infinity, alignment: moved ? .trailing : .leading)
                                .offset(x: moved ? 80 : -80)
                        } animation: { moved in
                            moved ? .linear(duration: 1.6) : .linear(duration: 0)
                        }
                    }
            }
    }
}
