import ActivityKit
import Foundation

/// Hands the Mac each token iOS gives for the Live Activity: the one that
/// starts it while the app sleeps, and each running activity's own.
enum LiveActivity {
    #if DEBUG
    private static let sandbox = true
    #else
    private static let sandbox = false
    #endif

    /// Runs for the app's life.
    static func follow() async {
        if RemoteAPI.sample {
            // The simulator cannot reach the Mac: show the made-up sessions instead.
            let now = Date().timeIntervalSince1970 * 1000
            let state = RemoteActivity(Sample.sessions.enumerated().map { index, session in
                RemoteSession(id: session.id, name: session.name, status: session.status, working: session.working,
                              waiting: session.waiting, since: now - Double(index + 1) * 95_000)
            })
            do {
                _ = try Activity.request(attributes: SessionsAttributes(), content: .init(state: state, staleDate: nil))
            } catch {
                print("live activity: \(error)")
            }
            return
        }
        guard RemoteAPI.configured else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await token in Activity<SessionsAttributes>.pushToStartTokenUpdates {
                    try? await RemoteAPI.register(RemotePushTokens(start: token.hex, sandbox: sandbox))
                }
            }
            group.addTask {
                // One activity at a time: the Mac updates the newest, so the rest end.
                for activity in Activity<SessionsAttributes>.activities.dropLast() {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                for await activity in Activity<SessionsAttributes>.activityUpdates {
                    for older in Activity<SessionsAttributes>.activities where older.id != activity.id {
                        await older.end(nil, dismissalPolicy: .immediate)
                    }
                    for await token in activity.pushTokenUpdates {
                        try? await RemoteAPI.register(RemotePushTokens(activity: token.hex, sandbox: sandbox))
                    }
                }
            }
        }
    }
}
