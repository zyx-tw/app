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
            Group {
                if let latest = context.state.latest {
                    Latest(latest: latest)
                } else {
                    Rows(state: context.state)
                }
            }
            .padding(Space.card)
            .widgetURL(RemoteActivity.link(to: Self.first(context.state)))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    // Clear of the island's rounded bottom corners.
                    Group {
                        if let latest = context.state.latest {
                            Latest(latest: latest)
                        } else {
                            Rows(state: context.state, spacing: Space.small)
                        }
                    }
                    .padding(.horizontal, Space.small)
                    .padding(.bottom, Space.medium)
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

/// The session that just finished or began to wait, alone: its title, then what it did or asks.
private struct Latest: View {
    let latest: RemoteActivity.Latest

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(latest.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(latest.state == .waiting ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                .lineLimit(1)
            Text(latest.line)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One line per session, its title alone: a session that waits for the person is orange.
private struct Rows: View {
    let state: RemoteActivity
    var spacing = Space.medium

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(state.rows.enumerated()), id: \.offset) { _, row in
                // Each row opens its own conversation.
                Link(destination: RemoteActivity.link(to: row.name)) {
                    Text(row.name)
                        .font(.subheadline.weight(row.state == .waiting ? .semibold : .regular))
                        .foregroundStyle(row.state == .waiting ? AnyShapeStyle(.orange) : row.state == .idle ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
