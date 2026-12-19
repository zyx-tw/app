import AppKit
import Chat
import SwiftUI
import ZyxKit
import ZyxUI

/// The tabs floating over the window's right (`TabsColumn`), as the phone lists them: the name on the left, the state on the right,
/// Kilo's face on Kilo's row. On the Mac it reads top to bottom, Kilo first, in ⌘1, ⌘2 order, then a new tab.
@available(macOS 26, *)
struct DeskSidebar: View {
    let tabs: Tabs
    @Environment(DeskAvatar.self) private var avatar

    var body: some View {
        List(selection: Binding(get: { tabs.current?.id }, set: { id in
            if let i = tabs.sessions.firstIndex(where: { $0.id == id }) { tabs.select(i) }
        })) {
            ForEach(tabs.sessions, id: \.id) { session in
                row(session)
                    .tag(session.id)
                    .contextMenu {
                        if !session.home { Button("Close Tab") { tabs.confirmClose(session) } }
                    }
            }
            .onMove { from, to in
                guard let first = from.first else { return }
                tabs.move(tabs.sessions[first].id, to: to > first ? to - 1 : to)
            }
            Button { tabs.open() } label: {
                Label("New Tab", systemImage: "plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("New Tab (⌘T)")
            // The Life page in the task list's old place (issue #401): a map of the 7 days, today's rings and the rest.
            if let life = tabs.life {
                Section("生活") {
                    VStack(spacing: Space.small) {
                        LifeMap(life: life)
                            .frame(height: ChatMetrics.lifeMap)
                            .clipShape(.rect(cornerRadius: Corner.card))
                        LifeRings(today: life.today)
                        LifeStats(today: life.today)
                    }
                    .selectionDisabled()
                    .listRowInsets(EdgeInsets(top: Space.tight, leading: Space.small, bottom: Space.small, trailing: Space.small))
                }
            }
        }
        .listStyle(.sidebar)
        // The glass under it is `TabsColumn`'s.
        .scrollContentBackground(.hidden)
    }

    private func row(_ session: Session) -> some View {
        let state = Self.state(session, board: tabs.board)
        return HStack(spacing: Space.small) {
            if session.home { avatar.face(state: state) }
            Text(session.title).lineLimit(1)
                .contentTransition(.opacity)
                .animation(.smooth, value: session.title)
            Spacer(minLength: 0)
            if session.engine == "codex" { Text("Codex").foregroundStyle(.secondary) }
            TabStateIcon(state)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.title)，\(session.engine == "codex" ? "Codex，" : "")\(state.words)")
        .help(session.model.isEmpty ? session.place : "\(session.place), \(session.model)")
    }

    /// What the tab does now, as the phone's sidebar says it.
    /// A tab whose task waits on the person waits on them too, though the tab itself is idle.
    static func state(_ session: Session, board: RemoteBoard = RemoteBoard()) -> TabState {
        if session.ask != nil || board.waits(on: session.sessionID) { return .waiting }
        if session.ended { return .problem }
        if session.working { return .working }
        if !session.tasks.isEmpty { return .background }
        return .idle
    }
}

/// Kilo's face from kilod, as the phone shows it: the active avatar's still for each state, or the zyx mark.
@available(macOS 26, *)
@MainActor @Observable
final class DeskAvatar {
    private(set) var manifest: AvatarManifest?
    private var id: String?
    private var stills: [String: NSImage] = [:]

    func face(state: TabState) -> some View {
        let name = Self.name(state)
        let still = manifest.flatMap { stills[$0.still(name)] }
        return KiloFace(still: still?.cgImage(forProposedRect: nil, context: nil, hints: nil), manifest: manifest, size: ChatMetrics.sidebarAvatar)
    }

    /// The avatar's state for a tab's.
    static func name(_ state: TabState) -> String {
        switch state {
        case .waiting: "waiting"
        case .working, .background: "working"
        default: "idle"
        }
    }

    /// Follows kilod's avatar while Desk runs: a new one shows within a minute.
    func follow(_ host: String) {
        // A screenshot's made-up tabs follow no host, unless `ZYX_DESK_AVATAR` names one to take the face from.
        let env = ProcessInfo.processInfo.environment
        let host = env["ZYX_DESK_AVATAR"] ?? host
        guard env["ZYX_DESK_SAMPLE"] == nil || env["ZYX_DESK_AVATAR"] != nil else { return }
        Task { [weak self] in
            while let self {
                await self.read(host)
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func read(_ host: String) async {
        guard let answer = await Kilod.ask(host, ["avatar": true]),
              let data = try? JSONSerialization.data(withJSONObject: answer),
              let found = try? JSONDecoder().decode(RemoteAvatar.self, from: data) else { return }
        guard found.id != id else { return }
        var fresh: [String: NSImage] = [:]
        for name in Set(found.manifest?.states.values.map(\.still) ?? []) {
            guard let file = await Kilod.ask(host, ["avatar_file": name]),
                  let text = file["data"] as? String, let bytes = Data(base64Encoded: text),
                  let image = NSImage(data: bytes) else { continue }
            fresh[name] = image
        }
        id = found.id
        stills = fresh
        manifest = found.manifest
    }
}
