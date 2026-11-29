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
            Rows(state: context.state)
                .padding(Space.card)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    // Clear of the island's rounded bottom corners.
                    Rows(state: context.state, spacing: Space.small)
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
        }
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

private struct Rows: View {
    let state: RemoteActivity
    var spacing = Space.medium

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(state.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Space.small) {
                    Image(systemName: Self.symbol(row.state))
                        .foregroundStyle(row.state == .waiting ? .orange : .secondary)
                    Text(row.name)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // A short counter, such as 48:12, so the time never wraps or is cut.
                    Text(Date(timeIntervalSince1970: row.since / 1000), style: .timer)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        // A timer takes all the width it is given: a fixed column keeps it to the right.
                        .frame(width: Space.wide * 2, alignment: .trailing)
                }
                .font(.subheadline)
            }
        }
    }

    static func symbol(_ state: RemoteActivity.State) -> String {
        switch state {
        case .waiting: "exclamationmark.circle.fill"
        case .working: "ellipsis.circle"
        case .idle: "checkmark.circle"
        }
    }
}
