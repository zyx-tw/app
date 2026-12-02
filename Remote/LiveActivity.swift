import ActivityKit
import Foundation
import os

/// Hands the Mac each token iOS gives for the Live Activity: the one that
/// starts it while the app sleeps, and each running activity's own.
enum LiveActivity {
    /// Apple's push host follows the signing, not the build: a development profile gets
    /// sandbox tokens even in a Release build. An App Store build carries no profile.
    private static let sandbox: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let profile = try? Data(contentsOf: url),
              // The profile is a plist inside a signature: cut out the plist and read it as one.
              let open = profile.range(of: Data("<?xml".utf8)),
              let close = profile.range(of: Data("</plist>".utf8), in: open.lowerBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: profile[open.lowerBound..<close.upperBound], format: nil)
                as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return false }
        return entitlements["aps-environment"] as? String == "development"
        #endif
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
    /// Each new activity replaces the one whose token is watched. ActivityKit gives the list in
    /// no promised order, so only the activity watched before is known to be older: that one ends.
    @MainActor private static func watchActivities() async {
        var watching: [Task<Void, Never>] = []
        var watched: String?
        func watch(_ activity: Activity<SessionsAttributes>) async {
            // Stop listening first: the old one ending must not tell the Mac there is none.
            watching.forEach { $0.cancel() }
            for older in Activity<SessionsAttributes>.activities where older.id == watched && older.id != activity.id {
                await older.end(nil, dismissalPolicy: .immediate)
            }
            watched = activity.id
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
        if let kept = running.last {
            // At launch no list says which is newest: keep one, end the rest.
            for other in running where other.id != kept.id { await other.end(nil, dismissalPolicy: .immediate) }
            await watch(kept)
        } else {
            // A reinstall or a reboot ends every activity without telling the Mac.
            await Registrar.shared.submit(RemotePushTokens(none: true, sandbox: sandbox), kind: .activity)
        }
        for await activity in Activity<SessionsAttributes>.activityUpdates {
            await watch(activity)
        }
        watching.forEach { $0.cancel() }
    }

    /// The app's notification token, for a finished session's notification that takes a reply.
    static func device(_ token: Data) async {
        guard RemoteAPI.configured, !RemoteAPI.sample else { return }
        await Registrar.shared.submit(RemotePushTokens(device: token.hex, sandbox: sandbox), kind: .device)
    }

    /// The app came to the front: send the latest tokens again, since a send may have given up
    /// while the tailnet was away. An activity swiped away while the app slept told the Mac
    /// nothing, so say that too.
    static func resend() async {
        guard RemoteAPI.configured, !RemoteAPI.sample else { return }
        await Registrar.shared.resend(none: running.isEmpty ? RemotePushTokens(none: true, sandbox: sandbox) : nil)
    }

    /// The activities still on screen and updatable: an ended one stays listed until it is dismissed.
    private static var running: [Activity<SessionsAttributes>] {
        Activity<SessionsAttributes>.activities.filter { $0.activityState == .active }
    }
}

/// Sends tokens to the Mac, one request at a time per kind, so a newer token never lands
/// before an older one that was already on its way. A request that left is let finish; then
/// the latest token of that kind goes, if it is not the one the Mac just took. Each token
/// carries when the phone got it, so the Mac also drops one that arrives after a newer one.
private actor Registrar {
    static let shared = Registrar()

    enum Kind { case start, activity, device }

    private var latest: [Kind: RemotePushTokens] = [:]
    private var delivered: [Kind: RemotePushTokens] = [:]
    private var draining: Set<Kind> = []
    /// Set when a new token or a resend should cut a wait between tries short.
    private var poked: Set<Kind> = []

    func submit(_ tokens: RemotePushTokens, kind: Kind) {
        var stamped = tokens
        stamped.order = Date().timeIntervalSince1970 * 1000
        latest[kind] = stamped
        poked.insert(kind)
        drain(kind)
    }

    /// Everything again, since the Mac may have lost it; `none` first says the phone has no activity.
    func resend(none: RemotePushTokens?) {
        if let none { submit(none, kind: .activity) }
        delivered.removeAll()
        for kind in latest.keys {
            poked.insert(kind)
            drain(kind)
        }
    }

    private func drain(_ kind: Kind) {
        guard !draining.contains(kind) else { return }
        draining.insert(kind)
        Task {
            var attempt = 0
            // Tries again while the tailnet is away, waiting longer each time, up to 10 tries a token.
            while let tokens = latest[kind], tokens != delivered[kind], attempt < 10 {
                poked.remove(kind)
                if let pusher = RemoteAPI.pusher, (try? await pusher.register(tokens)) != nil {
                    delivered[kind] = tokens
                    attempt = 0
                    continue
                }
                // The Mac may not have kept it: nothing of this kind counts as delivered now.
                delivered[kind] = nil
                await pause(seconds: min(300, 5 << attempt), unless: kind)
                // A newer token starts its own count.
                attempt = latest[kind] == tokens ? attempt + 1 : 0
            }
            draining.remove(kind)
        }
    }

    /// Waits, a second at a time, until the time is up or something pokes this kind.
    private func pause(seconds: Int, unless kind: Kind) async {
        for _ in 0..<seconds where !poked.contains(kind) {
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
