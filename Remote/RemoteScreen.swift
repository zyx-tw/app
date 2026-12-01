import SwiftUI

/// The Claude Code sessions on the Mac; one opens as a conversation.
struct RemoteScreen: View {
    /// The app's one navigation stack, shared with the services list.
    @Binding var path: NavigationPath
    /// A conversation to open once the list has it.
    @Binding var asked: RemoteAsk?

    @State private var sessions: [RemoteSession]?
    @State private var failed = false
    @State private var opening = false
    /// The session being renamed, with the name being typed.
    @State private var renaming: RemoteSession?
    @State private var newName = ""
    /// The session about to be ended, once asked.
    @State private var ending: RemoteSession?
    /// A command was asked of a session that is busy.
    @State private var busy = false

    var body: some View {
        content
            .navigationTitle("遠端")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await create() }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(opening)
                    .accessibilityLabel("新 session")
                }
            }
            .navigationDestination(for: RemoteSession.self) { ChatScreen(session: $0) }
            .alert("重新命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("名稱", text: $newName)
                Button("取消", role: .cancel) {}
                Button("儲存") {
                    let name = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
                    if let session = renaming, !name.isEmpty { command("/rename \(name)", in: session) }
                }
            }
            .confirmationDialog("結束 \(ending?.name ?? "")？", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }),
                                titleVisibility: .visible) {
                Button("結束", role: .destructive) { if let session = ending { command("/exit", in: session) } }
            } message: {
                Text("Claude Code 會關掉這個 session，對話紀錄還在，之後可以用 /resume 接回來。")
            }
            .alert("現在不能改", isPresented: $busy) {
                Button("好", role: .cancel) {}
            } message: {
                Text("Claude 正在做事或在等你回答，等它停下來再試。")
            }
            .task(id: asked) { if asked != nil { await load() } }
            .task {
                // The list follows the Mac while it is on screen.
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let sessions, !sessions.isEmpty {
            // The same rows as the trip's lists, so the services read as one app.
            ScrollView {
                LazyVStack(spacing: Space.medium) {
                    ForEach(sessions) { session in
                        NavigationLink(value: session) { SessionRow(session: session) }
                            .buttonStyle(.plain)
                            // Claude Code's own commands, typed into the session: only while it waits for nothing,
                            // so they do not land in a turn or a dialog.
                            .contextMenu {
                                Button("重新命名", systemImage: "pencil") { newName = session.name; renaming = session }
                                Button("結束", systemImage: "xmark.circle", role: .destructive) { ending = session }
                            }
                    }
                }
                .padding(.horizontal, Space.edge)
                .padding(.bottom, Space.section)
            }
            .refreshable { await load() }
        } else if sessions != nil {
            ContentUnavailableView {
                Label("沒有 session", systemImage: "terminal")
            } actions: {
                Button("開一個") { Task { await create() } }
            }
        } else if failed {
            ContentUnavailableView {
                Label("連不上 Mac", systemImage: "wifi.exclamationmark")
            } description: {
                Text("打開 Tailscale，並確認 Mac 醒著")
            } actions: {
                Button("再試一次") { Task { await load() } }
            }
        } else {
            ProgressView()
        }
    }

    private func load() async {
        do {
            let latest = try await RemoteAPI.sessions()
            sessions = latest
            failed = false
            // Opened once; a title no session has any more leaves the list on screen.
            if let ask = asked {
                asked = nil
                if let session = RemoteActivity.session(named: ask.name, in: latest) { path.append(session) }
            }
        } catch {
            // Keep the list already shown: one missed poll is not a failure.
            if sessions == nil { failed = true }
        }
    }

    /// Types one of Claude Code's commands into an idle session, then follows the list.
    private func command(_ line: String, in session: RemoteSession) {
        guard let latest = sessions?.first(where: { $0.id == session.id }), !latest.working, !latest.waiting else {
            busy = true
            return
        }
        Task {
            try? await RemoteAPI.send(line, to: session.id)
            try? await Task.sleep(for: .seconds(1))
            await load()
        }
    }

    private func create() async {
        opening = true
        defer { opening = false }
        try? await RemoteAPI.create()
        // Claude Code takes a moment to start and write its session file.
        try? await Task.sleep(for: .seconds(2))
        await load()
    }
}

/// One session: what state it is in at a glance, its name, and its status in words.
private struct SessionRow: View {
    let session: RemoteSession

    var body: some View {
        HStack(spacing: Space.medium) {
            Group {
                if session.waiting {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                } else if session.working {
                    ProgressView()
                } else {
                    Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                }
            }
            .font(.title3)
            .frame(width: 28)
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(session.name).font(.headline).lineLimit(1)
                Text(session.status)
                    .font(.subheadline)
                    .foregroundStyle(session.waiting ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 0)
        }
        .rowCard()
    }
}

#Preview {
    NavigationStack { RemoteScreen(path: .constant(NavigationPath()), asked: .constant(nil)) }
}

/// A conversation a tap asked for, by its title: each tap is its own, even for the same title.
struct RemoteAsk: Hashable {
    let name: String
    let id = UUID()
}

