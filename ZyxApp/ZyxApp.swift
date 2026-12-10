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
    /// How far the sidebar is open, from 0 (the conversation) to 1 (the sidebar): it follows the finger.
    @State private var reveal: CGFloat = 0
    /// Whether the drag under way opens the sidebar; nil until its direction is known.
    @State private var opening: Bool?
    @State private var width: CGFloat = 390
    @State private var creating = false

    var body: some View {
        Group {
            if let home, let api {
                let shown = picked ?? home
                // A new conversation is a new screen: nothing of the old one stays in its state.
                ChatScreen(session: shown, api: api, named: picked == nil ? "Kilo" : nil, bubbles: true, steps: picked != nil)
                    .id("\(shown.id)/\(opened)")
                    // Behind the sidebar the conversation blurs and dims as the sidebar comes into focus.
                    .blur(radius: reveal * Space.section)
                    .opacity(1 - 0.5 * reveal)
                    .onPreferenceChange(LatestPage.self) { latest = $0 }
                    // The sample opens a page by itself (`-remoteSamplePage <id>`), for a screenshot of it.
                    .task {
                        if RemoteAPI.sample, path.isEmpty, let id = UserDefaults.standard.string(forKey: "remoteSamplePage") {
                            path = [PageLink(id: id)]
                        }
                        // And with its sidebar open (`-remoteSampleSidebar YES`), or part way (`-remoteSampleReveal 0.4`).
                        if RemoteAPI.sample, UserDefaults.standard.bool(forKey: "remoteSampleSidebar") { reveal = 1 }
                        if RemoteAPI.sample, let part = UserDefaults.standard.object(forKey: "remoteSampleReveal") {
                            reveal = CGFloat((part as? NSNumber)?.doubleValue ?? Double("\(part)") ?? 0)
                        }
                        // And on a work tab (`-remoteSampleTab <id>`).
                        if RemoteAPI.sample, let id = UserDefaults.standard.string(forKey: "remoteSampleTab") {
                            picked = Sample.sessions.first { $0.id == id }
                        }
                    }
                    // A drag to the right brings the sidebar into focus under the finger, as in ChatGPT; a swipe to
                    // the left opens the last page, the way the system's swipe from the left edge comes back. One
                    // gesture beside the conversation's own, so it takes no tap and no scroll.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 16)
                            .onChanged { drag in
                                guard path.isEmpty else { return }
                                let x = drag.translation.width, y = drag.translation.height
                                if opening == nil, abs(x) > 8 || abs(y) > 8 { opening = x > 0 && abs(x) > abs(y) * 1.5 }
                                if opening == true { reveal = min(1, max(0, x / width)) }
                            }
                            .onEnded { drag in
                                defer { opening = nil }
                                let x = drag.translation.width, y = drag.translation.height
                                if opening == true {
                                    settle(open: drag.predictedEndTranslation.width > width * 0.4)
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
        // conversation in it: it never moves, hides or comes back as a tab changes or the sidebar opens, and it stays
        // over the sidebar to close it again.
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("分頁", systemImage: "sidebar.left") { settle(open: reveal < 1) }
            }
            // A new tab, opened at once: the same corner button, in the other corner.
            ToolbarItem(placement: .topBarTrailing) {
                Button("新分頁", systemImage: "square.and.pencil") { Task { await create() } }.disabled(creating)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max(1, $0) }
        // The sidebar is a layer of its own over the whole screen: it comes from a blur into focus as it opens.
        .overlay {
            if reveal > 0, let home, let api {
                Sidebar(api: api, home: home, shown: picked?.id ?? home.id) { session in
                    picked = session.id == home.id ? nil : session
                    settle(open: false)
                } close: { settle(open: false) }
                // It comes into focus ahead of the finger, so the rows read before the drag ends.
                .opacity(min(1, reveal * 1.6))
                .blur(radius: (1 - reveal) * Space.medium)
                .allowsHitTesting(reveal > 0.99)
                // A drag to the left takes it out of focus again, under the finger.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 16)
                        .onChanged { drag in
                            guard reveal > 0 else { return }
                            reveal = min(1, max(0, 1 + min(0, drag.translation.width) / width))
                        }
                        .onEnded { drag in settle(open: drag.predictedEndTranslation.width > -width * 0.4) }
                )
            }
        }
        // The Action button, Siri and Spotlight open Kilo too, with the field ready.
        .modifier(Summoned(picked: $picked, opened: $opened))
        // A notification is Kilo's: its tap opens Kilo, at its end.
        .onReceive(NotificationCenter.default.publisher(for: Notifications.opened)) { _ in
            picked = nil
            reveal = 0
            opened += 1
        }
        .task {
            // Often until the conversation is known, then now and then, for a `/clear` made elsewhere.
            while !Task.isCancelled {
                await read()
                try? await Task.sleep(for: .seconds(home == nil ? 2 : 5))
            }
        }
    }

    /// A new tab, opened in the conversation's place: the one the list did not hold before.
    private func create() async {
        guard let api else { return }
        creating = true
        defer { creating = false }
        let before = Set((try? await api.sessions())?.map(\.id) ?? [])
        guard (try? await api.create()) != nil, let list = try? await api.sessions(),
              let made = list.last(where: { !before.contains($0.id) }) else { return }
        picked = made
        settle(open: false)
    }

    /// The sidebar goes the rest of the way, open or closed.
    private func settle(open: Bool) {
        withAnimation(.snappy(duration: 0.3)) { reveal = open ? 1 : 0 }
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

/// The tabs on kilo, over the whole screen: Kilo at the bottom, by the thumb, and the work tabs above it, the
/// ones that wait on the person nearest Kilo, then by how lately they moved. Each row is the tab's name and an icon for
/// its state, on the right as the person's bubbles are, in a bubble's shape and room; the tab on screen, or the row
/// under the finger, fills it like a bubble. A tap opens one in the conversation's place; a tap on nothing, or a drag
/// to the left, closes it.
struct Sidebar: View {
    let api: RemoteAPI
    let home: RemoteSession
    let shown: String
    let open: (RemoteSession) -> Void
    let close: () -> Void
    @State private var sessions: [RemoteSession] = []

    var body: some View {
        GeometryReader { box in
            ScrollView {
                VStack(alignment: .trailing, spacing: Space.tight) {
                    Spacer(minLength: 0)
                    ForEach(Self.order(sessions.filter { $0.id != home.id }).reversed()) { row($0, name: $0.name) }
                    row(home, name: "Kilo")
                }
                // The conversation's own inset: the rows sit where the person's bubbles do.
                .padding(.horizontal, Space.edge)
                .padding(.bottom, Space.small)
                .frame(maxWidth: .infinity, minHeight: box.size.height, alignment: .bottomTrailing)
            }
            .defaultScrollAnchor(.bottom)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { Color.clear.contentShape(.rect).onTapGesture(perform: close) }
        .task {
            while !Task.isCancelled {
                if let list = try? await api.sessions() { sessions = list }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func row(_ session: RemoteSession, name: String) -> some View {
        Button { open(session) } label: {
            HStack(spacing: Space.small) {
                Text(name.isEmpty ? "新 session" : name).font(.body.weight(.semibold)).lineLimit(1)
                StateIcon(session: session)
            }
        }
        .buttonStyle(BubbleRow(picked: session.id == shown))
        .accessibilityLabel("\(name.isEmpty ? "新 session" : name)，\(Self.state(session))")
    }

    /// What the session does now, in a few words: the state icon's label.
    static func state(_ session: RemoteSession) -> String {
        if session.waiting { return "等你回覆" }
        if session.problem != nil { return "停下來了" }
        if session.limited != nil { return "額度用完，等恢復" }
        if session.working { return "工作中" }
        if session.background { return "背景工作中" }
        return "閒置"
    }

    /// Most relevant first: those that wait on the person, then by how lately they moved.
    static func order(_ list: [RemoteSession]) -> [RemoteSession] {
        list.sorted { a, b in a.waiting != b.waiting ? a.waiting : a.since > b.since }
    }
}

/// A sidebar row: the person's bubble, its shape and room, filled when it is the tab on screen or under the finger.
private struct BubbleRow: ButtonStyle {
    let picked: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChatBubble(.person, filled: picked || configuration.isPressed) { configuration.label }
            .animation(.snappy, value: configuration.isPressed)
    }
}

/// A tab's state as a symbol to the right of its name: one that moves while Claude works, the accent when it waits on
/// the person, still when idle.
private struct StateIcon: View {
    let session: RemoteSession

    var body: some View {
        Group {
            if session.waiting {
                Image(systemName: "exclamationmark.bubble.fill")
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.pulse, options: .repeating)
            } else if session.problem != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else if session.limited != nil {
                Image(systemName: "hourglass").foregroundStyle(.secondary)
            } else if session.working || session.background {
                Image(systemName: "ellipsis")
                    .foregroundStyle(session.working ? .primary : .secondary)
                    .symbolEffect(.variableColor.iterative, options: .repeating)
            } else {
                Image(systemName: "moon.zzz").foregroundStyle(.secondary)
            }
        }
        .font(.body)
        .frame(width: Control.icon)
        .accessibilityHidden(true)
    }
}
