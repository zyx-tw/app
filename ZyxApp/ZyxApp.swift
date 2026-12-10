import SwiftUI

/// Kilo: the conversation with Kilo, opened straight away. The other sessions are in a sidebar, opened by the round
/// button in the top-left corner or a drag from the left edge; one picked there takes the screen's place, and Kilo is
/// first in it to come back.
@main
struct ZyxApp: App {
    @UIApplicationDelegateAdaptor(Notifications.self) private var notifications

    /// The pages opened over the conversation, by a tap on a page card or a swipe to the left.
    @State private var path: [PageLink] = []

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
        }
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
    /// A session picked in the sidebar, shown in home's place; nil shows home.
    @State private var picked: RemoteSession?
    @State private var sidebar = false

    var body: some View {
        Group {
            if let home, let api {
                let shown = picked ?? home
                // A new conversation is a new screen: nothing of the old one stays in its state.
                ChatScreen(session: shown, api: api, named: picked == nil ? "Kilo" : nil, bubbles: true, steps: picked != nil)
                    .id("\(shown.id)/\(opened)")
                    // Nothing on top: no name, no state, no menu. The conversation and the field are the whole app,
                    // and the words stop under the status bar, as the safe area keeps them.
                    .toolbar(.hidden, for: .navigationBar)
                    // The sidebar's button, alone in the top-left corner. In a bar of the scroll view's own, so the
                    // words fade under it as they do under the status bar.
                    .safeAreaBar(edge: .top) {
                        HStack {
                            RoundButton(systemImage: "sidebar.left", label: "分頁") { withAnimation(.snappy) { sidebar = true } }
                            Spacer()
                        }
                        .padding(.horizontal, Space.medium)
                    }
                    .onPreferenceChange(LatestPage.self) { latest = $0 }
                    // The sample opens a page by itself (`-remoteSamplePage <id>`), for a screenshot of it.
                    .task {
                        if RemoteAPI.sample, path.isEmpty, let id = UserDefaults.standard.string(forKey: "remoteSamplePage") {
                            path = [PageLink(id: id)]
                        }
                        // And with its sidebar open (`-remoteSampleSidebar YES`).
                        if RemoteAPI.sample, UserDefaults.standard.bool(forKey: "remoteSampleSidebar") { sidebar = true }
                        // And on a work tab (`-remoteSampleTab <id>`).
                        if RemoteAPI.sample, let id = UserDefaults.standard.string(forKey: "remoteSampleTab") {
                            picked = Sample.sessions.first { $0.id == id }
                        }
                    }
                    // A swipe to the left opens the last page, the way a swipe to the right comes back. A drag to the
                    // right that starts at the left edge slides the sidebar in, as in Mail. One gesture beside the
                    // conversation's own, so it takes no tap from the button over the edge.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 24).onEnded { drag in
                            let x = drag.translation.width, y = drag.translation.height
                            guard abs(x) > abs(y) * 2, path.isEmpty else { return }
                            if x > 60, drag.startLocation.x < Space.section * 2 {
                                withAnimation(.snappy) { sidebar = true }
                            } else if x < -80, let latest {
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
        .overlay {
            if sidebar, let home, let api {
                Sidebar(api: api, home: home, shown: picked?.id ?? home.id) { session in
                    withAnimation(.snappy) {
                        picked = session.id == home.id ? nil : session
                        sidebar = false
                    }
                } close: { withAnimation(.snappy) { sidebar = false } }
            }
        }
        // A notification is Kilo's: its tap opens Kilo, at its end.
        .onReceive(NotificationCenter.default.publisher(for: Notifications.opened)) { _ in picked = nil; opened += 1 }
        .task {
            // Often until the conversation is known, then now and then, for a `/clear` made elsewhere.
            while !Task.isCancelled {
                await read()
                try? await Task.sleep(for: .seconds(home == nil ? 2 : 5))
            }
        }
    }

    private func read() async {
        guard let api else { return }
        do {
            let now = try await api.home()
            if now.id != home?.id {
                home = now
                UserDefaults.standard.set(now.id, forKey: Self.homeKey)
            }
            failed = false
        } catch {
            // A conversation already on screen stays: it says itself when it cannot be read.
            if home == nil { failed = true }
        }
    }
}

/// The sessions on kilo, from the left edge over the conversation, each with its state and Claude's last sentence: Kilo first, then those that wait on the person,
/// then the rest by how long ago they last moved. A tap opens one in the screen's place; a tap beside it, or a drag
/// to the left, closes it.
struct Sidebar: View {
    let api: RemoteAPI
    let home: RemoteSession
    let shown: String
    let open: (RemoteSession) -> Void
    let close: () -> Void
    @State private var sessions: [RemoteSession] = []

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.3).ignoresSafeArea().onTapGesture(perform: close)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.tight) {
                    row(home, name: "Kilo")
                    ForEach(Self.order(sessions.filter { $0.id != home.id })) { row($0, name: $0.name) }
                }
                .padding(Space.medium)
            }
            .frame(width: 300)
            .glassEffect(.regular, in: .rect(cornerRadius: Corner.card))
            .padding(.leading, Space.medium)
            .padding(.vertical, Space.medium)
            .transition(.move(edge: .leading).combined(with: .opacity))
            .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.width < -60 { close() } })
        }
        .task {
            while !Task.isCancelled {
                if let list = try? await api.sessions() { sessions = list }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func row(_ session: RemoteSession, name: String) -> some View {
        Button { open(session) } label: {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(name.isEmpty ? "新 session" : name).font(.body.weight(.semibold)).lineLimit(1)
                Text(Self.state(session)).font(.footnote).foregroundStyle(session.waiting ? Color.accentColor : .secondary)
                if let said = session.said {
                    Text(said).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.large)
            .padding(.vertical, Space.medium)
            .background(session.id == shown ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: Corner.inner))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// What the session does now, in a few words.
    static func state(_ session: RemoteSession) -> String {
        if session.waiting { return "等你回覆" }
        if session.problem != nil { return "停下來了" }
        if session.limited != nil { return "額度用完，等恢復" }
        if session.working { return "工作中" }
        if session.background { return "背景工作中" }
        return "閒置"
    }

    static func order(_ list: [RemoteSession]) -> [RemoteSession] {
        list.sorted { a, b in a.waiting != b.waiting ? a.waiting : a.since > b.since }
    }
}
