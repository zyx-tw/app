import SwiftUI

/// Kilo: the conversation with Kilo, opened straight away. The other sessions are in a sidebar, opened by the round
/// button in the top-left corner or a drag to the right; one picked there takes the screen's place, and Kilo is
/// first in it to come back. The task list is the same kind of layer from the right, opened by the count in the
/// top-right corner or a drag to the left from the right edge.
@main
struct ZyxApp: App {
    @UIApplicationDelegateAdaptor(Notifications.self) private var notifications

    /// The pages opened over the conversation, by a tap on a page card or a swipe to the left.
    @State private var path: [PageLink] = []
    @State private var sidebar = SidebarModel()
    @State private var avatar = AvatarModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                HomeScreen(path: $path)
                    .navigationDestination(for: PageLink.self) { link in
                        PageScreen(id: link.id)
                            .pageMarkdown(MarkdownRenderer { md in AnyView(MarkdownText(text: md)) })
                            .navigationBarTitleDisplayMode(.large)
                    }
            }
            // The whole screen, its bar and corner button too, blurs and dims behind the sidebar as it comes into
            // focus. The button stays where it is, under the sidebar, like the rest of the conversation.
            // A video in a reply or a page saves to Photos.
            .environment(\.saveVideo, .photos)
            .blur(radius: sidebar.reveal * Space.section)
            .opacity(1 - 0.5 * sidebar.reveal)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebar.width = max(1, $0) }
            .overlay {
                if sidebar.reveal > 0, let home = sidebar.home, let api = RemoteAPI.pusher {
                    Group {
                        switch sidebar.side {
                        case .tabs: Sidebar(api: api, home: home, model: sidebar)
                        case .tasks: TaskDrawer(api: api, model: sidebar)
                        }
                    }
                    // It comes into focus ahead of the finger, so the rows read before the drag ends.
                    .opacity(min(1, sidebar.reveal * 1.6))
                    .blur(radius: (1 - sidebar.reveal) * Space.medium)
                    .allowsHitTesting(sidebar.reveal > 0.99)
                    // A drag back toward its own edge takes it out of focus again, under the finger: to the left for
                    // the tabs, to the right for the tasks.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 16)
                            .onChanged { drag in
                                sidebar.reveal = min(1, max(0, 1 - max(0, sidebar.toward(drag.translation.width)) / sidebar.width))
                            }
                            .onEnded { drag in
                                sidebar.settle(open: sidebar.toward(drag.predictedEndTranslation.width) < sidebar.width * 0.4)
                            }
                    )
                }
            }
            .environment(sidebar)
            .environment(avatar)
            // Apple Health: asked for once Kilo wants it, and read again whenever the app comes to the front.
            .onChange(of: phase, initial: true) {
                if phase == .active {
                    Task { await Health.shared.foreground() }
                    Task { await Location.shared.foreground() }
                    Task { await Motion.shared.sync(front: true) }
                    Task { await EventKitAgenda.shared.take(front: true) }
                    Task { await ContactsBook.shared.take(front: true) }
                    Task { await PhotoBook.shared.take(front: true) }
                    #if DEBUG
                    if EventKitAgenda.checking { Task { await EventKitAgenda.shared.check() } }
                    if ContactsBook.checking { Task { await ContactsBook.shared.check() } }
                    if PhotoBook.checking { Task { await PhotoBook.shared.check() } }
                    #endif
                }
            }
        }
    }
}

/// The sidebar's state, shared by the screen it covers and the sidebar itself. The task list from the right is the
/// same layer with the other side's content: one of the two is open at a time.
@Observable @MainActor
final class SidebarModel {
    /// Which layer: the tabs, from the left, or the task list, from the right.
    enum Side { case tabs, tasks }
    var side: Side = .tabs
    /// How far the sidebar is open, from 0 (the conversation) to 1 (the sidebar): it follows the finger.
    var reveal: CGFloat = 0
    /// Whether the drag under way opens the sidebar; nil until its direction is known.
    var opening: Bool?
    /// Whether the drag under way began as a hold on the microphone, which opens nothing.
    var held = false
    var width: CGFloat = 390
    /// The home conversation, once known: the sidebar's bottom row.
    var home: RemoteSession?
    /// A session picked in the sidebar, shown in home's place; nil shows home.
    var picked: RemoteSession?
    /// The task list as last read: the top-right button counts it while the layer is closed.
    var board = RemoteBoard()

    /// Opens one side the rest of the way.
    func open(_ side: Side) {
        self.side = side
        settle(open: true)
    }

    /// How far a drag moves back toward the open side's own edge, which closes it.
    func toward(_ x: CGFloat) -> CGFloat { side == .tabs ? -x : x }

    /// The sidebar goes the rest of the way, open or closed.
    func settle(open: Bool) {
        withAnimation(.snappy(duration: 0.3)) { reveal = open ? 1 : 0 }
    }

    /// Shows a tab in the conversation's place and closes the sidebar.
    func show(_ session: RemoteSession) {
        picked = session.id == home?.id ? nil : session
        settle(open: false)
    }
}

/// The home conversation on kilo. kilod decides which conversation that is, so the app holds no id of its own:
/// after `/clear` the next read brings the new one.
struct HomeScreen: View {
    @Binding var path: [PageLink]
    /// The last home conversation known, kept on the phone: a launch shows it, as it was last read, at once, and
    /// the next read of kilod brings it up to date, instead of a blank screen while the tailnet comes back.
    @State private var home: RemoteSession? = UserDefaults.standard.string(forKey: Self.homeKey).map {
        RemoteSession(id: $0, name: "Kilo", status: "Idle", working: false, waiting: false, since: 0)
    }
    private static let homeKey = "homeConversation"
    /// The last page Kilo linked: a swipe to the left opens it, as the next screen.
    @State private var latest: String?
    @State private var failed = false
    /// Taps on notifications: each opens the conversation afresh, at its end. What was typed stays in `Drafts`.
    @State private var opened = 0
    /// kilo, the one machine this build knows.
    private let api = RemoteAPI.pusher
    @Environment(SidebarModel.self) private var sidebar
    @Environment(AvatarModel.self) private var avatar

    /// The state Kilo's face shows: its conversation's, as last read.
    private var kilo: String {
        (sidebar.home ?? home).map { AvatarManifest.state(of: $0) } ?? "idle"
    }

    var body: some View {
        @Bindable var avatar = avatar
        Group {
            if let home, let api {
                let picked = sidebar.picked
                let shown = picked ?? home
                // A new conversation is a new screen: nothing of the old one stays in its state.
                ChatScreen(session: shown, api: api, named: picked == nil ? "Kilo" : nil, bubbles: true, steps: picked != nil)
                    .id("\(shown.id)/\(opened)")
                    .onPreferenceChange(LatestPage.self) { latest = $0 }
                    // The sample opens a page by itself (`-remoteSamplePage <id>`), for a screenshot of it.
                    .task {
                        if RemoteAPI.sample, path.isEmpty, let id = UserDefaults.standard.string(forKey: "remoteSamplePage") {
                            path = [PageLink(id: id)]
                        }
                        // And with its sidebar open (`-remoteSampleSidebar YES`), or part way (`-remoteSampleReveal 0.4`).
                        if RemoteAPI.sample, UserDefaults.standard.bool(forKey: "remoteSampleSidebar") { sidebar.reveal = 1 }
                        // Or the task list (`-remoteSampleTasks YES`).
                        if RemoteAPI.sample, UserDefaults.standard.bool(forKey: "remoteSampleTasks") {
                            sidebar.side = .tasks
                            sidebar.reveal = 1
                        }
                        if RemoteAPI.sample, let part = UserDefaults.standard.object(forKey: "remoteSampleReveal") {
                            sidebar.reveal = CGFloat((part as? NSNumber)?.doubleValue ?? Double("\(part)") ?? 0)
                        }
                        // And on a work tab (`-remoteSampleTab <id>`).
                        if RemoteAPI.sample, let id = UserDefaults.standard.string(forKey: "remoteSampleTab") {
                            sidebar.picked = Sample.sessions.first { $0.id == id }
                        }
                    }
                    // A drag to the right brings the sidebar into focus under the finger, as in ChatGPT; one to the
                    // left that starts at the right edge brings the task list the same way. Any other swipe to the
                    // left opens the last page, the way the system's swipe from the left edge comes back. One
                    // gesture beside the conversation's own, so it takes no tap and no scroll.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 16)
                            .onChanged { drag in
                                // A finger that holds the microphone may wander: the drag is not the screen's.
                                if Voice.held { sidebar.held = true }
                                guard path.isEmpty, !sidebar.held else { return }
                                let x = drag.translation.width, y = drag.translation.height
                                if sidebar.opening == nil, abs(x) > 8 || abs(y) > 8 {
                                    let across = abs(x) > abs(y) * 1.5
                                    if across, x > 0 {
                                        sidebar.side = .tabs
                                        sidebar.opening = true
                                    } else if across, x < 0, drag.startLocation.x > sidebar.width - Space.edge * 2 {
                                        sidebar.side = .tasks
                                        sidebar.opening = true
                                    } else {
                                        sidebar.opening = false
                                    }
                                }
                                if sidebar.opening == true {
                                    sidebar.reveal = min(1, max(0, -sidebar.toward(x) / sidebar.width))
                                }
                            }
                            .onEnded { drag in
                                defer { sidebar.opening = nil; sidebar.held = false }
                                guard !sidebar.held else { return }
                                let x = drag.translation.width, y = drag.translation.height
                                if sidebar.opening == true {
                                    sidebar.settle(open: -sidebar.toward(drag.predictedEndTranslation.width) > sidebar.width * 0.4)
                                } else if path.isEmpty, x < -80, abs(x) > abs(y) * 2, let latest {
                                    path.append(PageLink(id: latest))
                                }
                            }
                    )
            } else if failed || api == nil {
                ContentUnavailableView {
                    Label("連不上", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("打開 Tailscale，並確認 kilo 醒著")
                } actions: {
                    Button("再試一次") { Task { await read() } }
                }
            } else {
                ProgressView()
            }
        }
        // Nothing on top but the sidebar's button, alone in the top-left corner: an item of the navigation bar, the
        // same glass circle, size and inset as the back button on a page. It belongs to the screen, not to the
        // conversation in it: it never moves, hides or comes back as a tab changes or the sidebar opens; the sidebar
        // covers it with the rest.
        // The button is the menu's lines, a long one over shorter ones. In Kilo's conversation Kilo itself sits in the
        // middle, bigger than the buttons, with its name under it (DESIGN.md, Avatar): a tap there changes the face.
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("分頁", systemImage: "text.alignleft") { sidebar.open(.tabs) }
            }
            // The task list's button, alone in the top-right corner: how many tasks wait on the person, if any.
            if api != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    TasksButton(board: sidebar.board) { sidebar.open(.tasks) }
                }
            }
            if sidebar.picked == nil, api != nil {
                ToolbarItem(placement: .principal) {
                    KiloHeader(state: kilo) { avatar.picking = true }
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .sheet(isPresented: $avatar.picking) {
            if let api { AvatarSheet(api: api) }
        }
        // A share, the Action button, Siri and Spotlight open Kilo too, with the field ready.
        .modifier(Summoned(key: home.flatMap { home in api.map { "\($0.machine.name)/\(home.id)" } }, reopen: openKilo))
        // A notification is Kilo's: its tap opens Kilo, at its end.
        .onReceive(NotificationCenter.default.publisher(for: Notifications.opened)) { _ in openKilo() }
        .task {
            if sidebar.home == nil { sidebar.home = home }
            // Often until the conversation is known, then now and then, for a `/clear` made elsewhere, and for
            // Kilo's state and face.
            while !Task.isCancelled {
                await read()
                if let api { await avatar.read(api) }
                if let api, let board = try? await api.board() { withAnimation(.snappy) { sidebar.board = board } }
                try? await Task.sleep(for: .seconds(home == nil ? 2 : 5))
            }
        }
    }

    /// Opens Kilo afresh, at its end, the sidebar closed.
    private func openKilo() {
        sidebar.picked = nil
        sidebar.reveal = 0
        opened += 1
    }

    private func read() async {
        guard let api else { return }
        do {
            let now = try await api.home()
            if now.id != home?.id {
                home = now
                UserDefaults.standard.set(now.id, forKey: Self.homeKey)
            }
            // Its state, for Kilo's face, at every read.
            sidebar.home = now
            failed = false
        } catch {
            // A conversation already on screen stays: it says itself when it cannot be read.
            if home == nil { failed = true }
        }
    }
}

/// The tabs on kilo, over the whole screen: Kilo at the bottom, by the thumb, and the work tabs above it, the
/// ones that wait on the person nearest Kilo, then by how lately they moved. Each row spans the width: the tab's name
/// on the left, an icon for its state on the right, in a bubble's shape and room; the tab on screen, or the row under
/// the finger, fills it like a bubble. A tap opens one in the conversation's place; a tap on nothing, or a drag to the
/// left, closes it. In the bottom-right corner, the button that opens a new tab.
struct Sidebar: View {
    let api: RemoteAPI
    let home: RemoteSession
    let model: SidebarModel
    @State private var sessions: [RemoteSession] = []
    @State private var creating = false

    var body: some View {
        // A navigation stack of its own, for its bottom bar: the new tab's button is the same bar button as the
        // screen's top-left one, its size and inset, in the bottom-right corner.
        NavigationStack {
            GeometryReader { box in
                ScrollView {
                    VStack(spacing: Space.tight) {
                        Spacer(minLength: 0)
                        ForEach(Self.order(sessions.filter { $0.id != home.id }, board: model.board).reversed()) { row($0, name: $0.name) }
                        row(home, name: "Kilo")
                    }
                    // The conversation's own inset: the rows line up with its bubbles.
                    .padding(.horizontal, Space.edge)
                    .frame(maxWidth: .infinity, minHeight: box.size.height, alignment: .bottom)
                    // A tap on nothing closes it; a row's own tap goes to the row.
                    .contentShape(.rect)
                    .onTapGesture { model.settle(open: false) }
                }
                .defaultScrollAnchor(.bottom)
                .scrollBounceBehavior(.basedOnSize)
            }
            // On the conversation's composer line: the same bottom and right insets (`bottomBar`).
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Spacer(minLength: 0)
                    CornerButton(title: "新分頁", symbol: "square.and.pencil") { Task { await create() } }
                        .disabled(creating)
                }
                .bottomBar()
            }
            .containerBackground(.clear, for: .navigation)
        }
        .task {
            while !Task.isCancelled {
                if let list = try? await api.sessions() { sessions = list }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// A new tab, opened at once in the conversation's place: the one the list did not hold before.
    private func create() async {
        creating = true
        defer { creating = false }
        let before = Set(sessions.map(\.id))
        guard (try? await api.create()) != nil, let list = try? await api.sessions() else { return }
        sessions = list
        if let made = list.last(where: { !before.contains($0.id) }) { model.show(made) }
    }

    private func row(_ session: RemoteSession, name: String) -> some View {
        Button { model.show(session) } label: {
            HStack(spacing: Space.small) {
                if session.id == home.id { AvatarView(state: AvatarManifest.state(of: session), size: 28) }
                Text(name.isEmpty ? "新 session" : name).font(.body.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if session.engine == "codex" { Text("Codex").font(.subheadline).foregroundStyle(.secondary) }
                StateIcon(session: session, board: model.board)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(BubbleRow(picked: session.id == (model.picked?.id ?? home.id)))
        .accessibilityLabel("\(name.isEmpty ? "新 session" : name)，\(session.engine == "codex" ? "Codex，" : "")\(Self.state(session, board: model.board))")
    }

    /// What the session does now, in a few words: the state icon's label.
    static func state(_ session: RemoteSession, board: RemoteBoard) -> String { tabState(session, board: board).words }

    /// A tab whose task waits on the person waits on them too, though the tab itself is idle.
    static func tabState(_ session: RemoteSession, board: RemoteBoard) -> TabState {
        if session.waiting || board.waits(on: session.id) { return .waiting }
        if session.problem != nil { return .problem }
        if session.limited != nil { return .limited }
        if session.working { return .working }
        if session.background { return .background }
        return .idle
    }

    /// Most relevant first: those that wait on the person, then by how lately they moved.
    static func order(_ list: [RemoteSession], board: RemoteBoard) -> [RemoteSession] {
        let waits = { (s: RemoteSession) in s.waiting || board.waits(on: s.id) }
        return list.sorted { a, b in waits(a) != waits(b) ? waits(a) : a.since > b.since }
    }
}

/// A sidebar row: the person's bubble, its shape and room, filled when it is the tab on screen or under the finger.
struct BubbleRow: ButtonStyle {
    let picked: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChatBubble(.person, filled: picked || configuration.isPressed) { configuration.label }
            .animation(.snappy, value: configuration.isPressed)
    }
}

/// The tab's state in the shared icon (`TabStateIcon`, the same on the Mac).
private struct StateIcon: View {
    let session: RemoteSession
    let board: RemoteBoard

    var body: some View { TabStateIcon(Sidebar.tabState(session, board: board)).font(.body) }
}
