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
            // The Life page in the task list's old place (issue #401): a map of the 7 days and today's numbers.
            if let life = tabs.life {
                Section("生活") {
                    VStack(spacing: Space.small) {
                        LifeMap(life: life)
                            .frame(height: ChatMetrics.lifeMap)
                            .clipShape(.rect(cornerRadius: Corner.card))
                        LifeNumbers(today: life.today)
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

/// The tabs in one row under the window's top bar, the setting View > Tabs on Top (issue #430): each tab a glass
/// capsule with what a row of the column shows (Kilo's face, the name, `TabStateIcon`), sharing the row as Safari's tabs
/// do and scrolling once they reach `tabNarrowest`, then New Tab. The tab on screen takes a wash of the accent color.
@available(macOS 26, *)
struct TabsRow: View {
    let tabs: Tabs
    @State private var width: CGFloat = 0

    var body: some View {
        let count = CGFloat(max(tabs.sessions.count, 1))
        let room = width - 2 * edge - tab - Space.small * count
        let each = min(max(room / count, tabNarrowest), tabWidest)
        GlassEffectContainer(spacing: Space.small) {
            ScrollView(.horizontal) {
                HStack(spacing: Space.small) {
                    ForEach(Array(tabs.sessions.enumerated()), id: \.element.id) { i, session in
                        RowTab(tabs: tabs, session: session, selected: i == tabs.selected)
                            .frame(width: each)
                            .draggable(session.id.uuidString)
                            .dropDestination(for: String.self) { dropped, _ in
                                guard let id = dropped.first.flatMap(UUID.init(uuidString:)) else { return false }
                                tabs.move(id, to: i)
                                return true
                            }
                            .transition(.scale.combined(with: .opacity))
                    }
                    Button { tabs.open() } label: {
                        Image(systemName: "plus").frame(width: tab, height: tab).contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("New Tab (⌘T)")
                    .accessibilityLabel("New Tab")
                }
                .padding(.horizontal, edge)
                .animation(.snappy, value: tabs.sessions.map(\.id))
            }
            .scrollIndicators(.never)
        }
        .padding(.vertical, edge)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// One tab of the row on top. Its close button shows on the tab on screen and on hover, as in Safari; Kilo's has none.
@available(macOS 26, *)
private struct RowTab: View {
    let tabs: Tabs
    let session: Session
    let selected: Bool
    @Environment(DeskAvatar.self) private var avatar
    @State private var hover = false

    var body: some View {
        let state = DeskSidebar.state(session, board: tabs.board)
        HStack(spacing: Space.small) {
            if session.home { avatar.face(state: state) }
            Text(session.title).lineLimit(1)
                .contentTransition(.opacity)
                .animation(.smooth, value: session.title)
            Spacer(minLength: 0)
            TabStateIcon(state)
            if !session.home, hover || selected {
                Button { tabs.confirmClose(session) } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Close Tab")
                .accessibilityLabel("Close \(session.title)")
                .transition(.opacity)
            }
        }
        // Clear of the capsule's round end: half its height in.
        .padding(.horizontal, tab / 2)
        .frame(height: tab)
        .contentShape(.capsule)
        .glassEffect(selected ? .regular.tint(Color.accentColor.opacity(0.2)).interactive() : .regular.interactive(),
                     in: .capsule)
        .onTapGesture { if let i = tabs.sessions.firstIndex(where: { $0 === session }) { tabs.select(i) } }
        .onHover { hover = $0 }
        .animation(.snappy, value: hover)
        .contextMenu {
            if !session.home { Button("Close Tab") { tabs.confirmClose(session) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(session.title)，\(state.words)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .help(session.model.isEmpty ? session.place : "\(session.place), \(session.model)")
    }
}
