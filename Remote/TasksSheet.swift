import SwiftUI

/// The work a session runs in the background: its shells, subagents, Monitors and workflows, each with a Stop.
struct TasksSheet: View {
    let tasks: [RemoteTask]
    let session: String
    let api: RemoteAPI
    /// Reads the conversation again, so the list follows what Claude Code says now.
    let reload: () async -> Void
    @Environment(\.dismiss) private var dismiss
    /// The tasks asked to stop, until the list no longer has them.
    @State private var stopping: Set<String> = []
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if tasks.isEmpty {
                    ContentUnavailableView("沒有背景工作", systemImage: "checkmark.circle")
                } else {
                    ScrollView {
                        VStack(spacing: Space.medium) {
                            ForEach(tasks) { task in
                                TaskRow(task: task, stopping: stopping.contains(task.id)) { stop(task) }
                            }
                        }
                        .padding(.horizontal, Space.edge)
                    }
                }
            }
            .navigationTitle("背景工作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                }
            }
            .alert("停不下來", isPresented: $failed) {
                Button("好", role: .cancel) {}
            } message: {
                Text("這個工作可能已經結束了。")
            }
        }
        .presentationDetents([.medium, .large])
        .animation(.snappy, value: tasks)
    }

    private func stop(_ task: RemoteTask) {
        stopping.insert(task.id)
        Task {
            do { try await api.stop(task: task.id, in: session) } catch { failed = true }
            await reload()
            stopping.remove(task.id)
        }
    }
}

/// One task: what it is, its kind, and Stop.
private struct TaskRow: View {
    let task: RemoteTask
    let stopping: Bool
    let stop: () -> Void

    var body: some View {
        HStack(spacing: Space.medium) {
            Image(systemName: symbol)
                .frame(width: Control.field, height: Control.field)
                .background(.fill.tertiary, in: .circle)
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(task.description.isEmpty ? task.label : task.description).font(.headline).lineLimit(1)
                Text(task.label).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if stopping {
                ProgressView()
            } else {
                Button("停止", role: .destructive, action: stop)
                    .buttonStyle(.glass)
            }
        }
        .rowCard()
    }

    private var symbol: String {
        switch task.kind {
        case "local_bash": "terminal"
        case "local_agent", "in_process_teammate", "remote_agent": "sparkles"
        case "local_workflow": "point.3.connected.trianglepath.dotted"
        case "mcp_task": "puzzlepiece.extension"
        default: "circle.dotted"
        }
    }
}
