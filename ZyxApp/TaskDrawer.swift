import SwiftUI

/// The task list, over the whole screen from the right: the sidebar's twin, its rows and room, read from kilod
/// (`GET /board`, kilo-tasks' states). Bottom up, by the thumb: what waits on the person, what tabs work on, what is
/// queued, then what closed today. A row opens the tab that owns its task in the conversation's place, or the issue
/// when no tab owns it; a tap on nothing, or a drag to the right, closes it.
struct TaskDrawer: View {
    let api: RemoteAPI
    let model: SidebarModel
    @Environment(\.openURL) private var openURL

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
                        section("今天完成", board.done.map(Row.done))
                        section("排隊", board.tasks(in: .queued).map(Row.task))
                        section("進行中", board.tasks(in: .working).map(Row.task))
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
        case .task(let task): task.title
        case .done(let done): done.title
        }
    }

    /// The state on the right: the owning tab's own icon, as in the sidebar, else one for the task's state.
    @ViewBuilder
    private func icon(_ row: Row) -> some View {
        switch row {
        case .task(let task):
            if task.state == "failed" {
                TabStateIcon(.problem).font(.body)
            } else if task.group == .waiting {
                TabStateIcon(.waiting).font(.body)
            } else if let session = task.session {
                TabStateIcon(Sidebar.tabState(session)).font(.body)
            } else {
                Image(systemName: task.state == "queued" ? "clock" : "pause.circle")
                    .font(.body).foregroundStyle(.secondary)
            }
        case .done:
            Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    private func words(_ row: Row) -> String {
        switch row {
        case .done: return "今天完成"
        case .task(let task):
            switch task.state {
            case "waiting": return "等你"
            case "failed": return "分頁停了 2 次，等你決定"
            case "owned": return task.session.map { Sidebar.state($0) } ?? "進行中"
            case "blocked": return "被其他工單擋住"
            case "held": return "案件表處理中"
            default: return "排隊中"
            }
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

/// The task list's button in the top-right corner: the number of open tasks, in the accent color while any waits on
/// the person; a navigation bar item, so it is the same glass circle as the sidebar's button.
struct TasksButton: View {
    let board: RemoteBoard
    let action: () -> Void

    var body: some View {
        let waiting = board.tasks(in: .waiting).count
        Button(action: action) {
            Text("\(board.tasks.count)")
                .monospacedDigit()
                .fontWeight(.semibold)
                .foregroundStyle(waiting > 0 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                .contentTransition(.numericText())
                .animation(.smooth, value: board.tasks.count)
        }
        .accessibilityLabel(waiting > 0 ? "工作清單，\(board.tasks.count) 件，\(waiting) 件等你" : "工作清單，\(board.tasks.count) 件")
    }
}
