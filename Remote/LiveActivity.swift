import ActivityKit
import Foundation
import os

/// Hands the Mac each token iOS gives for the Live Activity: the one that
/// starts it while the app sleeps, and each running activity's own.
enum LiveActivity {
    /// Apple's push host follows the signing, not the build: a development profile gets
    /// sandbox tokens even in a Release build. An App Store build carries no profile.
    private static let sandbox: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let profile = try? Data(contentsOf: url) else { return false }
        // The profile is a signed plist: the entitlement sits in it as plain text.
        let text = String(decoding: profile, as: UTF8.self)
        guard let key = text.range(of: "<key>aps-environment</key>") else { return false }
        return text[key.upperBound...].prefix(80).contains("<string>development</string>")
    }()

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
                Logger(subsystem: "tw.zyx.app", category: "live-activity").error("sample: \(error)")
            }
            return
        }
        guard RemoteAPI.configured else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await token in Activity<SessionsAttributes>.pushToStartTokenUpdates {
                    await Registrar.shared.submit(RemotePushTokens(start: token.hex, sandbox: sandbox), kind: .start)
                }
            }
            group.addTask { await watchActivities() }
        }
    }

    /// One activity at a time: the Mac updates the newest, so the rest end.
    /// Each new activity replaces the one whose token is watched.
    @MainActor private static func watchActivities() async {
        var watching: [Task<Void, Never>] = []
        func watch(_ announced: Activity<SessionsAttributes>) async {
            // 2 activities may be listed before the first is announced: keep the newest, not the announced one.
            let activity = Activity<SessionsAttributes>.activities.last ?? announced
            for older in Activity<SessionsAttributes>.activities where older.id != activity.id {
                await older.end(nil, dismissalPolicy: .immediate)
            }
            watching.forEach { $0.cancel() }
            watching = [
                Task {
                    for await token in activity.pushTokenUpdates {
                        await Registrar.shared.submit(RemotePushTokens(activity: token.hex, sandbox: sandbox), kind: .activity)
                    }
                },
                Task {
                    // Ended or swiped away: the Mac stops updating it and starts a new one when needed.
                    for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                        await Registrar.shared.submit(RemotePushTokens(none: true, sandbox: sandbox), kind: .activity)
                        return
                    }
                },
            ]
        }
        if let newest = Activity<SessionsAttributes>.activities.last {
            await watch(newest)
        } else {
            // A reinstall or a reboot ends every activity without telling the Mac.
            await Registrar.shared.submit(RemotePushTokens(none: true, sandbox: sandbox), kind: .activity)
        }
        for await activity in Activity<SessionsAttributes>.activityUpdates {
            await watch(activity)
        }
        watching.forEach { $0.cancel() }
    }

    /// The app came to the front: send the latest tokens again, since a send may have given up
    /// while the tailnet was away. An activity swiped away while the app slept told the Mac
    /// nothing, so say that too.
    static func resend() async {
        guard RemoteAPI.configured, !RemoteAPI.sample else { return }
        if Activity<SessionsAttributes>.activities.isEmpty {
            await Registrar.shared.submit(RemotePushTokens(none: true, sandbox: sandbox), kind: .activity)
        }
        await Registrar.shared.resend()
    }
}

/// Sends tokens to the Mac, one line of tries per kind: a new token of a kind replaces the
/// tries of the one before it, and never waits behind them.
private actor Registrar {
    static let shared = Registrar()

    enum Kind { case start, activity }

    private var latest: [Kind: RemotePushTokens] = [:]
    private var trying: [Kind: Task<Void, Never>] = [:]

    func submit(_ tokens: RemotePushTokens, kind: Kind) {
        latest[kind] = tokens
        trying[kind]?.cancel()
        trying[kind] = Task { await Self.send(tokens) }
    }

    func resend() {
        for (kind, tokens) in latest { submit(tokens, kind: kind) }
    }

    /// Tries again while the tailnet is away, waiting longer each time.
    private static func send(_ tokens: RemotePushTokens) async {
        for attempt in 0..<10 {
            if Task.isCancelled { return }
            if (try? await RemoteAPI.register(tokens)) != nil { return }
            try? await Task.sleep(for: .seconds(min(300, 5 << attempt)))
        }
    }
}
