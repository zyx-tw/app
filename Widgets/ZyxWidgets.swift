import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct ZyxWidgets: WidgetBundle {
    var body: some Widget {
        SessionsActivity()
        SessionsWidget()
        NewSessionControl()
    }
}

/// The Mac's sessions on the Lock Screen and in the Dynamic Island, those waiting first.
struct SessionsActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionsAttributes.self) { context in
            // Every session, always: the one that just finished stays in its place, marked Done.
            VStack(spacing: Space.medium) {
                Rows(state: context.state)
                Answer(latest: context.state.latest)
            }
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
                    } else if context.state.latest?.answerable == true {
                        Answer(latest: context.state.latest)
                            .padding(.horizontal, Space.small)
                            .padding(.bottom, Space.small)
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
struct Rows: View {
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

/// Yes and No for a waiting session's permission dialog, where the activity shows it. iOS asks for
/// Face ID first; the app sends the key without opening.
private struct Answer: View {
    let latest: RemoteActivity.Latest?

    var body: some View {
        if let latest, latest.answerable, let session = latest.session, let seen = latest.seen {
            // The buttons name the session they answer: several may wait, and the newest may be past the rows shown.
            HStack(spacing: Space.medium) {
                Text(latest.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(intent: AnswerIntent(session: session, seen: seen, yes: false)) { Text("No") }
                Button(intent: AnswerIntent(session: session, seen: seen, yes: true)) { Text("Yes") }
            }
            .buttonStyle(.glass)
            .tint(.primary)
        }
    }
}

/// Every session of every machine, on the Home Screen and in StandBy. It asks the machines itself,
/// every 15 minutes and whenever the app looks.
struct SessionsWidget: Widget {
    static let kind = "Sessions"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: Provider()) { entry in
            SessionsView(state: entry.state)
            // The system's own widget background, as Mail and Calendar beside it.
            .containerBackground(.background, for: .widget)
            .widgetURL(RemoteActivity.link(to: entry.state?.rows.first?.name))
        }
        .configurationDisplayName("Sessions")
        .description("Claude Code sessions")
        .supportedFamilies([.systemSmall, .systemMedium])
    }

    struct Entry: TimelineEntry {
        let date: Date
        /// Nil when no machine answered.
        let state: RemoteActivity?
    }

    struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> Entry {
            Entry(date: .now, state: RemoteActivity(rows: [.init(name: "Session", state: .idle, since: 0)], waiting: 0))
        }

        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
            nonisolated(unsafe) let done = completion
            Task { done(await entry()) }
        }

        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            nonisolated(unsafe) let done = completion
            Task { done(Timeline(entries: [await entry()], policy: .after(.now.addingTimeInterval(15 * 60)))) }
        }

        private func entry() async -> Entry {
            let found = await withTaskGroup(of: [RemoteSession]?.self) { group in
                for machine in RemoteMachine.all { group.addTask { try? await RemoteAPI(machine: machine).sessions() } }
                var all: [[RemoteSession]] = []
                for await sessions in group { if let sessions { all.append(sessions) } }
                return all
            }
            return Entry(date: .now, state: found.isEmpty ? nil : RemoteActivity(found.flatMap { $0 }))
        }
    }
}

/// Control Center's button for a new session.
struct NewSessionControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "tw.zyx.app.new-session") {
            ControlWidgetButton(action: NewSessionIntent()) {
                Label("新 session", systemImage: "plus.bubble")
            }
        }
        .displayName("新 session")
    }
}

/// The star in a column on the left, with how many wait or work under it, as the Calendar widget shows its date;
/// the sessions on the right where there is room.
private struct SessionsView: View {
    let state: RemoteActivity?
    @Environment(\.widgetFamily) private var family

    var body: some View {
        HStack(alignment: .top, spacing: Space.large) {
            Summary(state: state)
            if family != .systemSmall {
                Group {
                    if let state, !state.rows.isEmpty {
                        Rows(state: state, spacing: Space.small)
                    } else {
                        Text(state == nil ? "連不上" : "沒有 session").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct Summary: View {
    let state: RemoteActivity?

    private var waiting: Int { state?.waiting ?? 0 }
    private var working: Int { state?.rows.filter { $0.state == .working }.count ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.hairline) {
            Image("Star")
                .resizable()
                .scaledToFit()
                .frame(width: 34, height: 34)
            Spacer(minLength: 0)
            Text(String(waiting > 0 ? waiting : working))
                .font(.largeTitle.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(waiting > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            Text(waiting > 0 ? "等你" : "工作中")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxHeight: .infinity, alignment: .leading)
    }
}
