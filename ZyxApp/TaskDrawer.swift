import SwiftUI

/// The task list, over the whole screen from the right: the sidebar's twin, its rows and room, read from kilod
/// (`GET /board`, kilo-tasks' states). Bottom up, by the thumb: what waits on the person, then one line each for what
/// tabs work on, what is queued and what closed today, which a tap unfolds (issue #305). A row opens the tab that owns its task in the conversation's place, or the issue
/// when no tab owns it; a tap on nothing, or a drag to the right, closes it.
struct TaskDrawer: View {
    let api: RemoteAPI
    let model: SidebarModel
    @Environment(\.openURL) private var openURL
    /// The groups unfolded, by title.
    @State private var unfolded: Set<String> = []

    private var board: RemoteBoard { model.board }

    var body: some View {
        // A navigation stack of its own, as the sidebar has, so the rows sit in the same place under the bar.
        NavigationStack {
            GeometryReader { box in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.section) {
                        Spacer(minLength: 0)
                        if board.tasks.isEmpty && board.done.isEmpty {
                            Text("沒有工單").font(.body).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            fold("今天完成", board.done.map(Row.done))
                            fold("排隊", board.tasks(in: .queued).map(Row.task))
                            fold("進行中", board.tasks(in: .working).map(Row.task))
                        }
                        section("等你", board.tasks(in: .waiting).map(Row.task))
                    }
                    // The conversation's own inset: the rows line up with its bubbles, and the sidebar's.
                    .padding(.horizontal, Space.edge)
                    .frame(maxWidth: .infinity, minHeight: box.size.height, alignment: .bottom)
                    // A tap on nothing closes it; a row's own tap goes to the row.
                    .contentShape(.rect)
                    .onTapGesture { model.settle(open: false) }
                }
                .defaultScrollAnchor(.bottom)
                .scrollBounceBehavior(.basedOnSize)
            }
            // The sidebar's bottom bar holds its new-tab button; this one holds nothing, but keeps the same bottom edge.
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: Control.field).bottomBar()
            }
            .containerBackground(.clear, for: .navigation)
        }
        .animation(.snappy, value: board)
        .task {
            // Often while open: a task kilo-tasks changes shows within seconds.
            while !Task.isCancelled {
                if let read = try? await api.board() { model.board = read }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// One row of the list: an open task or one closed today.
    private enum Row: Identifiable {
        case task(RemoteBoardTask)
        case done(RemoteBoardDone)

        var id: String {
            switch self {
            case .task(let task): task.key
            case .done(let done): "done/" + done.key
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [Row]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Space.tight) {
                // In line with the words in the bubbles under it.
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, Space.large)
                ForEach(rows) { row($0) }
            }
            .transition(.blurReplace)
        }
    }

    /// A group that asks nothing of the person: its name and count on one line, its rows behind it.
    @ViewBuilder
    private func fold(_ title: String, _ rows: [Row]) -> some View {
        if !rows.isEmpty {
            DisclosureGroup(isExpanded: Binding(get: { unfolded.contains(title) }, set: { open in
                withAnimation(.snappy) { if open { unfolded.insert(title) } else { unfolded.remove(title) } }
            })) {
                VStack(alignment: .leading, spacing: Space.tight) {
                    ForEach(rows) { row($0) }
                }
            } label: {
                Text("\(title) \(rows.count)").monospacedDigit()
            }
            .disclosureGroupStyle(FoldedGroup())
            .transition(.blurReplace)
        }
    }

    private func row(_ row: Row) -> some View {
        Button { open(row) } label: {
            HStack(spacing: Space.small) {
                Text(title(row)).font(.body.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 0)
                icon(row)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(BubbleRow(picked: false))
        .accessibilityLabel(title(row) + "，" + words(row))
    }

    private func title(_ row: Row) -> String {
        switch row {
        case .task(let task): task.shown
        case .done(let done): done.shown
        }
    }

    /// The state on the right, as the Mac's column shows it (`TaskStateIcon`).
    @ViewBuilder
    private func icon(_ row: Row) -> some View {
        switch row {
        case .task(let task): TaskStateIcon(task, tab: task.session.map { Sidebar.tabState($0, board: board) }).font(.body)
        case .done: TaskStateIcon().font(.body)
        }
    }

    private func words(_ row: Row) -> String {
        switch row {
        case .task(let task): TaskStateIcon.words(task, tab: task.session.map { Sidebar.tabState($0, board: board) })
        case .done: TaskStateIcon.words(nil, tab: nil)
        }
    }

    /// The tab that owns it, in the conversation's place; else the issue.
    private func open(_ row: Row) {
        if case .task(let task) = row, let session = task.session {
            model.show(session)
            return
        }
        let url: String
        switch row {
        case .task(let task): url = task.url
        case .done(let done): url = done.url
        }
        if let link = URL(string: url) { openURL(link) }
        model.settle(open: false)
    }
}

/// A folded group's line, in the list's own columns: the words where the rows' words start, the chevron in the column
/// of their state icons. The system's style puts its chevron outside that column.
private struct FoldedGroup: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack(spacing: Space.small) {
                    configuration.label
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .frame(width: Control.icon)
                        .accessibilityHidden(true)
                }
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, Space.large)
                .frame(minHeight: Control.field)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "已展開" : "已收合")
            if configuration.isExpanded { configuration.content.transition(.blurReplace) }
        }
    }
}

/// The task list's button in the top-right corner: how many tasks wait on the person, in the accent color, and a plain
/// list icon when none does (issue #305: the number of every open task told them nothing). A navigation bar item, so
/// it is the same glass circle as the sidebar's button.
struct TasksButton: View {
    let board: RemoteBoard
    let action: () -> Void

    var body: some View {
        let waiting = board.tasks(in: .waiting).count
        Button(action: action) {
            if waiting > 0 {
                Text("\(waiting)")
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.numericText())
                    .animation(.smooth, value: waiting)
            } else {
                // An image of its own, not one in a text, keeps the bar's button a circle.
                Image(systemName: "checklist")
            }
        }
        .accessibilityLabel(waiting > 0 ? "工作清單，\(waiting) 件等你" : "工作清單")
    }
}
