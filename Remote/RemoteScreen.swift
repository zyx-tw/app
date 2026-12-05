import SwiftUI

/// The Claude Code sessions on every machine the build knows, each marked with its machine; one opens as a conversation.
struct RemoteScreen: View {
    /// The app's one navigation stack, shared with the services list.
    @Binding var path: NavigationPath
    /// A conversation to open once the list has it.
    @Binding var asked: RemoteAsk?

    @State private var sessions: [HostedSession]?
    @State private var failed = false
    /// The machine a new session is starting on, until it shows in the list.
    @State private var opening: RemoteMachine?
    @State private var openFailed = false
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
                            plus
                        }
                        .disabled(opening != nil)
                        .accessibilityLabel("新 session")
                    } else {
                        Button {
                            if let machine = machines.first { Task { await create(on: machine) } }
                        } label: {
                            plus
                        }
                        .disabled(opening != nil)
                        .accessibilityLabel("新 session")
                    }
                }
            }
            .navigationDestination(for: HostedSession.self) { hosted in
                ChatScreen(session: hosted.session, api: RemoteAPI(machine: hosted.machine)) { fresh in
                    // The pane resumed another conversation: show that one in this one's place.
                    var quiet = Transaction()
                    quiet.disablesAnimations = true
                    withTransaction(quiet) {
                        if !path.isEmpty { path.removeLast() }
                        path.append(HostedSession(machine: hosted.machine, session: fresh))
                    }
                }
            }
            .alert("開不了新 session", isPresented: $openFailed) {
                Button("好", role: .cancel) {}
            } message: {
                Text("\(machines.count > 1 ? "那台機器" : "Mac") 沒有回應，或 Claude Code 沒有啟動。")
            }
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
        if let sessions, !sessions.isEmpty || opening != nil {
            // The same rows as the trip's lists, so the services read as one app. A list, for the system's own
            // swipe: swiping a row to the left ends its session.
            List {
                // The new session's place, while Claude Code starts: it turns into the real row.
                if let opening {
                    HStack(spacing: Space.medium) {
                        ProgressView()
                        Text("開啟中").foregroundStyle(.secondary)
                        Spacer()
                        if machines.count > 1 { Text(opening.name).foregroundStyle(.secondary) }
                    }
                    .padding(Space.card)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: Corner.card))
                    .listRowInsets(EdgeInsets(top: Space.medium / 2, leading: Space.edge, bottom: Space.medium / 2, trailing: Space.edge))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                ForEach(sessions) { session in
                    Button { path.append(session) } label: { SessionRow(session: session.session, machine: machines.count > 1 ? session.machine.name : nil) }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: Space.medium / 2, leading: Space.edge,
                                                  bottom: Space.medium / 2, trailing: Space.edge))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            // The icon alone; the word stays for VoiceOver.
                            Button(role: .destructive) { end(session) } label: { Label("結束", systemImage: "xmark") }
                                .labelStyle(.iconOnly)
                        }
                }
                // A long press picks a row up; dropped elsewhere, it takes that place on every client.
                .onMove(perform: move)
            }
            .listStyle(.plain)
            // What scrolls under the title fades and blurs away, as in the conversation and on the Mac.
            .scrollEdgeEffectStyle(.soft, for: .top)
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

    /// The add button, a spinner while a session starts.
    @ViewBuilder private var plus: some View {
        if opening != nil { ProgressView() } else { Image(systemName: "plus") }
    }

    /// Asks every machine at once and shows each one's rows as soon as it answers; a machine that does not answer
    /// keeps its rows from before, so one asleep or restarting neither blanks nor holds up the others.
    private func load() async {
        var any = false
        await withTaskGroup(of: (RemoteMachine, [RemoteSession]?).self) { group in
            for machine in machines {
                group.addTask { (machine, try? await RemoteAPI(machine: machine).sessions()) }
            }
            for await (machine, fresh) in group {
                guard let fresh else { continue }
                any = true
                show(fresh, from: machine)
            }
        }
        // Keep the list already shown: one missed poll is not a failure.
        if !any && sessions == nil { failed = true }
    }

    /// Puts one machine's sessions in place of its old rows, in the order of the machines.
    private func show(_ fresh: [RemoteSession], from machine: RemoteMachine) {
        let rows = fresh.map { HostedSession(machine: machine, session: $0) }
        var latest: [HostedSession] = []
        for each in machines {
            latest += each == machine ? rows : (sessions ?? []).filter { $0.machine == each }
        }
        ended.subtract(ended.filter { $0.hasPrefix("\(machine.name)/") && !rows.map(\.id).contains($0) })
        // A session that opens or ends slides in or out of the list.
        withAnimation(.snappy) { sessions = latest.filter { !ended.contains($0.id) } }
        failed = false
        // A tap on the Live Activity names a session of kilo, which sends the pushes: it waits for kilo's
        // list, then opens once. A title no session has any more leaves the list on screen.
        // The sample opens a conversation by itself (`-remoteSampleOpen Carrel`), for a screenshot of what is in it.
        if RemoteAPI.sample, path.isEmpty, !Self.opened, let name = UserDefaults.standard.string(forKey: "remoteSampleOpen"),
           let hosted = rows.first(where: { $0.session.name == name }) {
            Self.opened = true
            path.append(hosted)
        }
        if machine == RemoteAPI.pusher?.machine, let ask = asked {
            asked = nil
            if let session = RemoteActivity.session(named: ask.name, in: fresh),
               let hosted = rows.first(where: { $0.session == session }) { path.append(hosted) }
        }
    }

    @MainActor private static var opened = false

    /// Ends a session with Claude Code's /exit, only while it waits for nothing: the command would otherwise land
    /// in a turn or a dialog. The conversation stays; /resume brings it back.
    /// Moves a row, then tells its machine: the tabs there take the same order.
    private func move(from: IndexSet, to place: Int) {
        guard var list = sessions, let first = from.first else { return }
        let hosted = list[first]
        list.move(fromOffsets: from, toOffset: place)
        withAnimation(.snappy) { sessions = list }
        guard let index = list.firstIndex(of: hosted) else { return }
        let target = list[..<index].filter { $0.machine == hosted.machine }.count
        Task {
            do { try await RemoteAPI(machine: hosted.machine).move(hosted.session.id, to: target) } catch {}
            await load()
        }
    }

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
        let before = Set((sessions ?? []).filter { $0.machine == machine }.map(\.session.id))
        withAnimation(.snappy) { opening = machine }
        do {
            try await RemoteAPI(machine: machine).create()
        } catch {
            withAnimation(.snappy) { opening = nil }
            openFailed = true
            return
        }
        // Claude Code takes a few seconds to start and write its session file: look until it is there, then open it.
        for _ in 0..<20 {
            try? await Task.sleep(for: .seconds(1))
            await load()
            if let fresh = sessions?.first(where: { $0.machine == machine && !before.contains($0.session.id) }) {
                withAnimation(.snappy) { opening = nil }
                path.append(fresh)
                return
            }
        }
        withAnimation(.snappy) { opening = nil }
        openFailed = true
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
                } else if session.background {
                    Image(systemName: "hourglass").foregroundStyle(.green)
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

