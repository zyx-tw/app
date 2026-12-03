import SwiftUI

/// kilo: the Claude Code sessions on kilo alone, which run there with no terminal.
@main
struct KiloApp: App {
    @State private var path = NavigationPath()

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                RemoteScreen(path: $path)
            }
        }
    }
}
