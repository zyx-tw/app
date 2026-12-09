import SwiftUI

/// zyx: one conversation with Kilo. It opens straight into it, with no list before.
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

    var body: some View {
        Group {
            if let home, let api {
                // A new conversation is a new screen: nothing of the old one stays in its state.
                ChatScreen(session: home, api: api, named: "Kilo", bubbles: true).id("\(home.id)/\(opened)")
                    // Nothing on top: no name, no state, no menu. The conversation and the field are the whole app,
                    // and the words stop under the status bar, as the safe area keeps them.
                    .toolbar(.hidden, for: .navigationBar)
                    .onPreferenceChange(LatestPage.self) { latest = $0 }
                    // The sample opens a page by itself (`-remoteSamplePage <id>`), for a screenshot of it.
                    .task {
                        if RemoteAPI.sample, path.isEmpty, let id = UserDefaults.standard.string(forKey: "remoteSamplePage") {
                            path = [PageLink(id: id)]
                        }
                    }
                    // A swipe to the left opens the last page, the way a swipe to the right comes back.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 24).onEnded { drag in
                            let x = drag.translation.width, y = drag.translation.height
                            guard x < -80, abs(x) > abs(y) * 2, let latest, path.isEmpty else { return }
                            path.append(PageLink(id: latest))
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
        .onReceive(NotificationCenter.default.publisher(for: Notifications.opened)) { _ in opened += 1 }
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
