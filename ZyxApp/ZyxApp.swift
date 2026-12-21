import SwiftUI

/// Kilo: the conversation with Kilo, opened straight away. The other sessions are in a sidebar, opened by the round
/// button in the top-left corner or a drag to the right; one picked there takes the screen's place, and Kilo is
/// first in it to come back. The Life page (`LifeScreen`, issue #401) opens from the map button in the top-right
/// corner.
@main
struct ZyxApp: App {
    @UIApplicationDelegateAdaptor(Notifications.self) private var notifications

    /// The pages opened over the conversation, by a tap on a page card.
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
                    Sidebar(api: api, home: home, model: sidebar)
                    // It comes into focus ahead of the finger, so the rows read before the drag ends.
                    .opacity(min(1, sidebar.reveal * 1.6))
                    .blur(radius: (1 - sidebar.reveal) * Space.medium)
                    .allowsHitTesting(sidebar.reveal > 0.99)
                    // A drag to the left takes it out of focus again, under the finger.
                    .modifier(SidebarDrag(sidebar: sidebar) { drag in
                        sidebar.reveal = min(1, max(0, 1 - max(0, -drag.translation.width) / sidebar.width))
                    } ended: { drag in
                        sidebar.settle(open: -drag.predictedEndTranslation.width < sidebar.width * 0.4)
                    })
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
                    Task { await ScreenTime.shared.sync(front: true) }
                    Task { _ = await PhoneTakers.all(front: true) }
                    Task { await BluetoothScan.shared.take(front: true) }
                    Task { await HomeBox.shared.take(front: true) }
                    Task { await ShareSender.shared.flush() }
                    // In front, Kilo's phone jobs come through a held request, within a second (issue #371).
                    FrontBell.shared.start {
                        async let bluetooth: Void = BluetoothScan.shared.take(front: true)
                        async let home: Void = HomeBox.shared.take(front: true)
                        _ = await (bluetooth, home)
                    }
                    Task { await FleetingNotices.clear() }
                    #if DEBUG
                    if NoticeLook.sampling { Task { await NoticeLook.sample() } }
                    #endif
                    #if DEBUG
                    // `-openPage <id>` opens a dev.zyx.tw page at launch, to look at a page on a device.
                    if path.isEmpty, let id = UserDefaults.standard.string(forKey: "openPage") { path = [PageLink(id: id)] }
                    if EventKitAgenda.checking { Task { await EventKitAgenda.shared.check() } }
                    if ContactsBook.checking { Task { await ContactsBook.shared.check() } }
                    if PhotoBook.checking { Task { await PhotoBook.shared.check() } }
                    if ShareCheck.checking { Task { await ShareCheck.run() } }
                    #endif
                } else {
                    FrontBell.shared.stop()
                    // Leaving the front, nothing stays part way: a drag the system took (the home indicator, Control
                    // Centre, a call) left the whole screen blurred behind a sidebar not yet there (issue #428).
                    sidebar.letGo(open: false)
                }
            }
        }
    }
}

/// The sidebar's state, shared by the screen it covers and the sidebar itself.
@Observable @MainActor
final class SidebarModel {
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
    /// The task list as last read: the sidebar's button counts what waits on the person, and a tab whose task waits
    /// shows waiting.
    var board = RemoteBoard()

    /// The sidebar goes the rest of the way, open or closed.
    func settle(open: Bool) {
        withAnimation(.snappy(duration: 0.3)) { reveal = open ? 1 : 0 }
    }

    /// After a drag that ended with no `onEnded`, as when the system takes the touch: its flags clear, and a sidebar
    /// left part way goes the rest of the way, to the nearer end, or to `open` when given. One fully open stays.
    func letGo(open: Bool? = nil) {
        opening = nil
        held = false
        guard reveal > 0, reveal < 1 else { return }
        settle(open: open ?? (reveal >= 0.5))
    }

    /// Shows a tab in the conversation's place and closes the sidebar.
    func show(_ session: RemoteSession) {
        picked = session.id == home?.id ? nil : session
        settle(open: false)
    }
}

/// A drag that moves the sidebar. SwiftUI calls `onEnded` only for a drag the finger ends: one the system takes (a
/// swipe along the home indicator, Control Centre, an alert) just stops, and left the sidebar part way, the whole
/// screen blurred under it (issue #428). The gesture state resets on both, so its fall settles what `onEnded` did not.
struct SidebarDrag: ViewModifier {
    let sidebar: SidebarModel
    let changed: (DragGesture.Value) -> Void
    let ended: (DragGesture.Value) -> Void
    @GestureState private var down = false

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                // In the window's space, so where it started compares with `SideScroll`'s frames.
                DragGesture(minimumDistance: 16, coordinateSpace: .global)
                    .updating($down) { _, down, _ in down = true }
                    .onChanged(changed)
                    .onEnded(ended)
            )
            // After `onEnded`, when it came: then nothing is left part way and this changes nothing.
            .onChange(of: down) { if !down { DispatchQueue.main.async { sidebar.letGo() } } }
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
    @State private var failed = false
    /// Taps on notifications: each opens the conversation afresh, at its end. What was typed stays in `Drafts`.
    @State private var opened = 0
    /// The Life page, over the conversation.
    @State private var life = false
    /// kilo, the one machine this build knows.
    private let api = RemoteAPI.pusher
    @Environment(SidebarModel.self) private var sidebar
    @Environment(AvatarModel.self) private var avatar

    var body: some View {
        Group {
            if let home, let api {
                let picked = sidebar.picked
                let shown = picked ?? home
                // A new conversation is a new screen: nothing of the old one stays in its state.
                ChatScreen(session: shown, api: api, named: picked == nil ? "Kilo" : nil, bubbles: true, steps: picked != nil)
                    .id("\(shown.id)/\(opened)")
                    // The sample opens a page by itself (`-remoteSamplePage <id>`), for a screenshot of it.
                    .task {
                        if RemoteAPI.sample, path.isEmpty, let id = UserDefaults.standard.string(forKey: "remoteSamplePage") {
                            path = [PageLink(id: id)]
                        }
                        // And with its sidebar open (`-remoteSampleSidebar YES`), or part way (`-remoteSampleReveal 0.4`).
                        if RemoteAPI.sample, UserDefaults.standard.bool(forKey: "remoteSampleSidebar") { sidebar.reveal = 1 }
                        if RemoteAPI.sample, let part = UserDefaults.standard.object(forKey: "remoteSampleReveal") {
                            sidebar.reveal = CGFloat((part as? NSNumber)?.doubleValue ?? Double("\(part)") ?? 0)
                        }
                        // Or on the Life page (`-remoteSampleLife YES`).
                        if RemoteAPI.sample, UserDefaults.standard.bool(forKey: "remoteSampleLife") { life = true }
                        // And on a work tab (`-remoteSampleTab <id>`).
                        if RemoteAPI.sample, let id = UserDefaults.standard.string(forKey: "remoteSampleTab") {
                            sidebar.picked = Sample.sessions.first { $0.id == id }
                        }
                    }
                    // A drag to the right brings the sidebar into focus under the finger, as in ChatGPT; a swipe to
                    // the left opens the Life page, which a swipe from the left edge closes again, as any pushed
                    // screen (issue #356; a page Kilo linked opens from its card). One gesture beside the
                    // conversation's own, so it takes no tap and no scroll; a swipe to the right on a message is a
                    // reply, which holds this one back (`ReplySwipe.active`), and a drag that starts on a table or
                    // code that scrolls sideways is that block's alone (`SideScroll`, issue #445).
                    .modifier(SidebarDrag(sidebar: sidebar) { drag in
                                // A finger that holds the microphone may wander, and a swipe on a message answers it:
                                // the drag is not the screen's.
                                if Voice.held { sidebar.held = true }
                                if sidebar.opening == nil, !sidebar.held, SideScroll.holds(drag.startLocation) {
                                    sidebar.held = true
                                }
                                if ReplySwipe.active, !sidebar.held {
                                    sidebar.held = true
                                    sidebar.opening = nil
                                    withAnimation(.snappy) { sidebar.reveal = 0 }
                                }
                                guard path.isEmpty, !sidebar.held else { return }
                                let x = drag.translation.width, y = drag.translation.height
                                if sidebar.opening == nil, abs(x) > 8 || abs(y) > 8 {
                                    sidebar.opening = x > 0 && abs(x) > abs(y) * 1.5
                                }
                                if sidebar.opening == true {
                                    sidebar.reveal = min(1, max(0, x / sidebar.width))
                                }
                    } ended: { drag in
                                defer { sidebar.opening = nil; sidebar.held = false }
                                guard !sidebar.held else { return }
                                let x = drag.translation.width, y = drag.translation.height
                                if sidebar.opening == true {
                                    sidebar.settle(open: drag.predictedEndTranslation.width > sidebar.width * 0.4)
                                } else if path.isEmpty, x < -80, abs(x) > abs(y) * 2, api != nil {
                                    life = true
                                }
                    })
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
        // The button is the menu's lines, a long one over shorter ones. Nothing sits in the middle: no face, no name
        // (issue #390).
        .toolbar {
            // The sidebar's button: how many tasks wait on the person, if any, else the menu's lines. Their tabs are
            // first in the sidebar, by Kilo's row (issue #356: the task list is gone, the number stays).
            ToolbarItem(placement: .topBarLeading) {
                TabsButton(board: sidebar.board) { sidebar.settle(open: true) }
            }
            // The Life page, alone in the top-right corner, where the task list's button was (issue #401).
            if api != nil, sidebar.picked == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("生活", systemImage: "map") { life = true }
                }
            }
        }
        .navigationDestination(isPresented: $life) { if let api { LifeScreen(api: api) } }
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
    @State private var screenTime = false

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
                    CornerButton(title: "螢幕使用時間", symbol: "hourglass") { screenTime = true }
                    Spacer(minLength: 0)
                    CornerButton(title: "新分頁", symbol: "square.and.pencil") { Task { await create() } }
                        .disabled(creating)
                }
                .bottomBar()
            }
            .containerBackground(.clear, for: .navigation)
        }
        .sheet(isPresented: $screenTime) { ScreenTimeScreen() }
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

/// The sidebar's button in the top-left corner: how many tasks wait on the person, in the accent color, and the menu's
/// lines when none does. A navigation bar item, so it is the same glass circle as a page's back button.
struct TabsButton: View {
    let board: RemoteBoard
    let action: () -> Void

    var body: some View {
        let waiting = board.tasks(in: .waiting).count
        Button(action: action) {
            if waiting > 0 {
                Text("\(waiting)")
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.numericText())
                    .animation(.smooth, value: waiting)
            } else {
                // An image of its own, not one in a text, keeps the bar's button a circle.
                Image(systemName: "text.alignleft")
            }
        }
        .accessibilityLabel(waiting > 0 ? "分頁，\(waiting) 件等你" : "分頁")
    }
}
