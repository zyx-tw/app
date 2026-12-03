import SwiftUI
import WidgetKit

/// kilo: the Claude Code sessions on kilo alone, which run there with no terminal.
@main
struct KiloApp: App {
    init() {
        // Here and not in a view: when kilod's push starts a Live Activity, iOS wakes the app in the background
        // without a window, and the new activity's token must still reach kilod.
        Task { await LiveActivity.follow() }
    }

    @Environment(\.scenePhase) private var phase
    @State private var path = NavigationPath()
    /// The conversation a tap on the Live Activity asked for, until the list opens it.
    @State private var asked: RemoteAsk?

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                RemoteScreen(path: $path, asked: $asked)
            }
            .onOpenURL { url in
                // A tap on the Live Activity: straight to that conversation.
                guard let name = RemoteActivity.opening(url) else { return }
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { path = NavigationPath() }
                asked = name.map(RemoteAsk.init)
            }
        }
        .onChange(of: phase) { _, now in
            if now == .active { Task { await LiveActivity.resend() } }
            if now == .background { WidgetCenter.refreshSessions() }
        }
    }
}
