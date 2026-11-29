import SwiftUI

/// The Claude Code sessions on the Mac; one opens as a conversation.
struct RemoteScreen: View {
    /// The app's one navigation stack, shared with the services list.
    @Binding var path: NavigationPath

    @State private var sessions: [RemoteSession]?
    @State private var failed = false
    @State private var opening = false

    var body: some View {
        content
            .navigationTitle("遠端")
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
            List(sessions) { session in
                NavigationLink(value: session) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.name).lineLimit(1)
                        Text(session.status)
                            .font(.subheadline)
                            .foregroundStyle(session.waiting ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    }
                }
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
            sessions = try await RemoteAPI.sessions()
            failed = false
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

#Preview {
    NavigationStack { RemoteScreen(path: .constant(NavigationPath())) }
}
