import SwiftUI

/// zyx: one conversation with Kilo. It opens straight into it, with no list before.
@main
struct ZyxApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack { HomeScreen() }
        }
    }
}

/// The home conversation on kilo. kilod decides which conversation that is, so the app holds no id of its own:
/// after `/clear` the next read brings the new one.
struct HomeScreen: View {
    @State private var home: RemoteSession?
    @State private var failed = false
    /// kilo, the one machine this build knows.
    private let api = RemoteAPI.pusher

    var body: some View {
        Group {
            if let home, let api {
                // A new conversation is a new screen: nothing of the old one stays in its state.
                ChatScreen(session: home, api: api, named: "Kilo", bubbles: true).id(home.id)
                    // Nothing on top: no name, no state, no menu. The conversation and the field are the whole app,
                    // and the words stop under the status bar, as the safe area keeps them.
                    .toolbar(.hidden, for: .navigationBar)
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
            if now.id != home?.id { home = now }
            failed = false
        } catch {
            // A conversation already on screen stays: it says itself when it cannot be read.
            if home == nil { failed = true }
        }
    }
}
