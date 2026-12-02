import SwiftUI

/// The Claude Code sessions on every machine the build knows, each marked with its machine; one opens as a conversation.
struct RemoteScreen: View {
    /// The app's one navigation stack, shared with the services list.
    @Binding var path: NavigationPath
    /// A conversation to open once the list has it.
    @Binding var asked: RemoteAsk?

    @State private var sessions: [HostedSession]?
    @State private var failed = false
    @State private var opening = false
    /// Sessions swiped away and told to exit, hidden until their machine stops listing them.
    @State private var ended: Set<String> = []
    /// A session was swiped away while Claude works or waits for an answer.
    @State private var busy = false

    var body: some View {
        content
            .navigationTitle("遠端")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // One machine opens at once; with more, a menu asks which.
                    if machines.count > 1 {
                        Menu {
                            ForEach(machines) { machine in
                                Button(machine.name) { Task { await create(on: machine) } }
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .disabled(opening)
                        .accessibilityLabel("新 session")
                    } else {
                        Button {
                            if let machine = machines.first { Task { await create(on: machine) } }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .disabled(opening)
                        .accessibilityLabel("新 session")
                    }
                }
            }
            .navigationDestination(for: HostedSession.self) { ChatScreen(session: $0.session, api: RemoteAPI(machine: $0.machine)) }
            .alert("現在不能結束", isPresented: $busy) {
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
            // The same rows as the trip's lists, so the services read as one app. A list, for the system's own
            // swipe: swiping a row to the left ends its session.
            List {
                ForEach(sessions) { session in
                    Button { path.append(session) } label: { SessionRow(session: session.session, machine: machines.count > 1 ? session.machine.name : nil) }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: Space.medium / 2, leading: Space.edge,
                                                  bottom: Space.medium / 2, trailing: Space.edge))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("結束", systemImage: "xmark", role: .destructive) { end(session) }
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, Space.section, for: .scrollContent)
            .refreshable { await load() }
        } else if sessions != nil {
            ContentUnavailableView {
                Label("沒有 session", systemImage: "terminal")
            } actions: {
                if machines.count > 1 {
                    Menu("開一個") {
                        ForEach(machines) { machine in
                            Button(machine.name) { Task { await create(on: machine) } }
                        }
                    }
                } else if let machine = machines.first {
                    Button("開一個") { Task { await create(on: machine) } }
                }
            }
        } else if failed {
            ContentUnavailableView {
                Label("連不上", systemImage: "wifi.exclamationmark")
            } description: {
                Text("打開 Tailscale，並確認 \(machines.map(\.name).joined(separator: "、")) 醒著")
            } actions: {
                Button("再試一次") { Task { await load() } }
            }
        } else {
            ProgressView()
        }
    }

    private var machines: [RemoteMachine] { RemoteMachine.all }

    /// Asks every machine at once and keeps what each said; a machine that did not answer keeps its rows from
    /// before, so one asleep or restarting does not blank the others.
    private func load() async {
        let answers = await withTaskGroup(of: (RemoteMachine, [RemoteSession]?).self) { group in
            for machine in machines {
                group.addTask { (machine, try? await RemoteAPI(machine: machine).sessions()) }
            }
            var all: [(RemoteMachine, [RemoteSession]?)] = []
            for await answer in group { all.append(answer) }
            return all
        }
        let answered = answers.filter { $0.1 != nil }
        guard !answered.isEmpty else {
            // Keep the list already shown: one missed poll is not a failure.
            if sessions == nil { failed = true }
            return
        }
        var latest: [HostedSession] = []
        for machine in machines {
            if let fresh = answers.first(where: { $0.0 == machine })?.1 {
                latest += fresh.map { HostedSession(machine: machine, session: $0) }
            } else {
                latest += (sessions ?? []).filter { $0.machine == machine }
            }
        }
        ended.formIntersection(latest.map(\.id))
        // A session that opens or ends slides in or out of the list.
        withAnimation(.snappy) { sessions = latest.filter { !ended.contains($0.id) } }
        failed = false
        // Opened once; a title no session has any more leaves the list on screen. The island's taps come from the
        // machine that sends the pushes.
        if let ask = asked {
            asked = nil
            let pushed = latest.filter(\.machine.push)
            if let session = RemoteActivity.session(named: ask.name, in: pushed.map(\.session)),
               let hosted = pushed.first(where: { $0.session == session }) { path.append(hosted) }
        }
    }

    /// Ends a session with Claude Code's /exit, only while it waits for nothing: the command would otherwise land
    /// in a turn or a dialog. The conversation stays; /resume brings it back.
    private func end(_ hosted: HostedSession) {
        let session = hosted.session
        guard !session.working, !session.waiting else { busy = true; return }
        withAnimation(.snappy) {
            ended.insert(hosted.id)
            sessions?.removeAll { $0.id == hosted.id }
        }
        Task {
            do { try await RemoteAPI(machine: hosted.machine).send("/exit", to: session.id) } catch {
                // Not sent: the row comes back.
                ended.remove(hosted.id)
                await load()
            }
        }
    }

    private func create(on machine: RemoteMachine) async {
        opening = true
        defer { opening = false }
        try? await RemoteAPI(machine: machine).create()
        // Claude Code takes a moment to start and write its session file.
        try? await Task.sleep(for: .seconds(2))
        await load()
    }
}

/// One session: what state it is in at a glance, its name, and its status in words.
private struct SessionRow: View {
    let session: RemoteSession
    /// The machine it runs on, shown when there is more than one.
    let machine: String?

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
            if let machine {
                Text(machine).font(.subheadline).foregroundStyle(.secondary)
            }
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

