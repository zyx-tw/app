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
            // The simulator cannot reach the Mac: show the made-up sessions instead, once the
            // app is in front, since iOS starts an activity only for an app on screen.
            try? await Task.sleep(for: .seconds(1))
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
                    await register(RemotePushTokens(start: token.hex, sandbox: sandbox))
                }
            }
            group.addTask { await watchActivities() }
        }
    }

    /// One activity at a time: the Mac updates the newest, so the rest end.
    /// Each new activity replaces the one whose token is watched.
    @MainActor private static func watchActivities() async {
        var watching: [Task<Void, Never>] = []
        func watch(_ activity: Activity<SessionsAttributes>) async {
            for older in Activity<SessionsAttributes>.activities where older.id != activity.id {
                await older.end(nil, dismissalPolicy: .immediate)
            }
            watching.forEach { $0.cancel() }
            watching = [
                Task {
                    for await token in activity.pushTokenUpdates {
                        await register(RemotePushTokens(activity: token.hex, sandbox: sandbox))
                    }
                },
                Task {
                    // Ended or swiped away: the Mac stops updating it and starts a new one when needed.
                    for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                        await register(RemotePushTokens(none: true, sandbox: sandbox))
                        return
                    }
                },
            ]
        }
        if let newest = Activity<SessionsAttributes>.activities.last {
            await watch(newest)
        } else {
            // A reinstall or a reboot ends every activity without telling the Mac.
            await register(RemotePushTokens(none: true, sandbox: sandbox))
        }
        for await activity in Activity<SessionsAttributes>.activityUpdates {
            await watch(activity)
        }
        watching.forEach { $0.cancel() }
    }

    /// Tries again while the tailnet is away, waiting longer each time.
    private static func register(_ tokens: RemotePushTokens) async {
        for attempt in 0..<10 {
            if (try? await RemoteAPI.register(tokens)) != nil { return }
            try? await Task.sleep(for: .seconds(min(300, 5 << attempt)))
            if Task.isCancelled { return }
        }
    }
}
