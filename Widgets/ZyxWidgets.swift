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
                // A dark see-through card, as other apps' activities on the Lock Screen, not solid black.
                .activityBackgroundTint(.black.opacity(0.35))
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

/// One line per session: those waiting first, then the one that just finished, then the idle ones, then those
/// working, each with its state on the right. A working title is faint, since nothing is asked of the person yet;
/// an idle one is bright, ready for them. The Lock Screen does not play animations, so none is drawn.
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
        case .idle: return 2
        case .working: return 3
        }
    }

    var body: some View {
        let rows = state.rows.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(rows, id: \.offset) { _, row in
                // Each row opens its own conversation.
                Link(destination: RemoteActivity.link(to: row.name)) {
                    HStack(spacing: Space.medium) {
                        Text(row.name)
                            .foregroundStyle(row.state == .waiting ? AnyShapeStyle(.orange)
                                : row.state == .working ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .font(.body.weight(row.state == .waiting || done(row) ? .semibold : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(done(row) ? "Done" : Self.label(row.state))
                            .font(.subheadline)
                            .foregroundStyle(row.state == .waiting ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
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
