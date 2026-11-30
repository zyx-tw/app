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

