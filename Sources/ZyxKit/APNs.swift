#if canImport(CryptoKit)
import CryptoKit
#else
// swift-crypto: CryptoKit's API on Linux, where kilod signs its pushes.
import Crypto
#endif
import Foundation

/// Apple's push service, as kilod uses it for the phone's Live Activity and the zyx app's notifications.
public enum APNs {
    /// The app's bundle id with Apple's suffix for Live Activity pushes.
    public static let topic = "tw.zyx.kilo.push-type.liveactivity"
    /// The Swift type name of the phone's `ActivityAttributes`.
    public static let attributes = "SessionsAttributes"

    /// The zyx app's bundle id: Kilo's messages go to it as plain notifications.
    public static let messageTopic = "tw.zyx.app"
    /// The most a notification says of a message; the rest is in the conversation.
    public static let excerptLength = 300

    /// A message of Kilo's as the notification shows it: its words without Markdown marks, cut at
    /// `excerptLength`. Nil when no words are left.
    public static func excerpt(_ markdown: String) -> String? {
        let lines = Markdown.plain(markdown).split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
        let words = lines.joined(separator: "\n")
        guard !words.isEmpty else { return nil }
        return words.count > excerptLength ? String(words.prefix(excerptLength - 1)) + "…" : words
    }

    /// The JSON body of one of Kilo's messages: a plain notification from Kilo, with a sound, in Kilo's thread.
    public static func message(_ words: String) throws -> Data {
        let aps: [String: Any] = ["alert": ["title": "Kilo", "body": words], "sound": "default", "thread-id": "kilo"]
        return try JSONSerialization.data(withJSONObject: ["aps": aps], options: .sortedKeys)
    }

    public static func host(sandbox: Bool) -> String {
        sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
    }

    /// The signed token Apple asks for: ES256 over the key id, the team and the time.
    public static func token(keyID: String, teamID: String, key: P256.Signing.PrivateKey, at time: Date) throws -> String {
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID], options: .sortedKeys)
        let claims = try JSONSerialization.data(withJSONObject: ["iss": teamID, "iat": Int(time.timeIntervalSince1970)], options: .sortedKeys)
        let signed = header.base64URL + "." + claims.base64URL
        // JWS wants the raw r and s, 64 bytes, not DER.
        let signature = try key.signature(for: Data(signed.utf8)).rawRepresentation
        return signed + "." + signature.base64URL
    }

    /// What the person reads when a step lights up the Dynamic Island.
    public struct Alert: Equatable, Sendable {
        public let title: String
        public let body: String
        /// A quiet alert starts the activity without a sound.
        public let sound: Bool

        public init(title: String, body: String, sound: Bool = true) {
            self.title = title
            self.body = body
            self.sound = sound
        }
    }

    public enum Step: Equatable, Sendable {
        case start(RemoteActivity, Alert)
        case update(RemoteActivity, Alert?)
        case end(RemoteActivity)

        /// How long Apple keeps a step for a phone that is away. A start or an update shows the
        /// sessions as they were, so it goes stale fast. A start goes stale first: it would bring
        /// back an activity for work that may be over. An end only removes the activity, so it waits longer.
        public var expiration: TimeInterval {
            switch self {
            case .start: 60
            case .update: 300
            case .end: 4 * 3600
            }
        }

        /// High priority only to alert: low priority does not count against Apple's budget.
        public var priority: Int {
            switch self {
            case .start: 10
            case .update(_, let alert): alert == nil ? 5 : 10
            case .end: 10
            }
        }
    }

    /// The JSON body of one step.
    public static func payload(_ step: Step, at time: Date) throws -> Data {
        var aps: [String: Any] = ["timestamp": Int(time.timeIntervalSince1970)]
        let state: RemoteActivity
        var alert: Alert?
        switch step {
        case .start(let shown, let said):
            aps["event"] = "start"
            // From iOS 18, the phone gets the new activity's update token only when asked.
            aps["input-push-token"] = 1
            aps["attributes-type"] = attributes
            aps["attributes"] = [String: String]()
            state = shown
            alert = said
        case .update(let shown, let said):
            aps["event"] = "update"
            state = shown
            alert = said
        case .end(let shown):
            aps["event"] = "end"
            aps["dismissal-date"] = Int(time.timeIntervalSince1970)
            state = shown
        }
        aps["content-state"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
        if let alert {
            var said: [String: Any] = ["title": alert.title, "body": alert.body]
            if alert.sound { said["sound"] = "default" }
            aps["alert"] = said
        }
        return try JSONSerialization.data(withJSONObject: ["aps": aps], options: .sortedKeys)
    }

    /// Apple refuses a body larger than this.
    public static let largest = 4096

    /// How long to wait after a failed push before the next: Apple asks callers to back off.
    /// A refused key waits an hour, a server error 15 minutes as Apple asks; anything else
    /// doubles from 30 seconds up to 15 minutes. An expired signed token is not the key's
    /// fault: a fresh one fixes it, so it waits 30 seconds, then 20 minutes, doubling up to an hour.
    public static func pause(status: Int, failures: Int, reason: String? = nil) -> TimeInterval {
        // A fresh signed token fixes it once. Failing again means kilod's clock is off: Apple
        // refuses new signed tokens more often than every 20 minutes, so it waits that long, doubling.
        if status == 403 && reason == "ExpiredProviderToken" {
            return failures <= 1 ? 30 : min(3600, 20 * 60 * pow(2, Double(failures - 2)))
        }
        if status == 403 { return 3600 }
        if (500...599).contains(status) { return 15 * 60 }
        return min(15 * 60, 30 * pow(2, Double(max(0, failures - 1))))
    }

    /// The `reason` in Apple's error body.
    public static func reason(_ body: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reason"] as? String
    }

    /// Apple's answers that mean the token is gone for good.
    public static func dropsToken(status: Int, body: Data) -> Bool {
        if status == 410 { return true }
        let reason = reason(body)
        return status == 400 && (reason == "BadDeviceToken" || reason == "DeviceTokenNotForTopic")
    }
}

/// Decides, once a second, what the Live Activity should hear next.
public struct ActivityFeed: Sendable {
    /// The last state Apple accepted, nil while no activity runs.
    public private(set) var shown: RemoteActivity?
    /// Each session's state at the last look; nil before the first, so a
    /// launch does not alert for sessions that were already waiting.
    private var seen: [String: RemoteActivity.State]?
    private var idleSince: Date?
    /// An alert Apple has not taken yet, with the session and the state that raised it:
    /// it rides the next step until Apple takes it, or until the session leaves that state.
    private var pending: Pending?
    /// When Apple last took an alert.
    private var alertedAt: Date?

    private struct Pending: Sendable {
        let alert: APNs.Alert
        let session: String
        let state: RemoteActivity.State
        let latest: RemoteActivity.Latest
    }
    /// The session the activity shows alone, until it leaves the state that raised its alert.
    private var latest: (session: String, value: RemoteActivity.Latest)?

    /// An activity with nothing running or waiting ends after this long.
    public static let linger: TimeInterval = 10 * 60
    /// The shortest time between 2 alerts. An alert is priority 10 and spends Apple's budget,
    /// so a session that flips between work and rest must not alert each time.
    public static let alertGap: TimeInterval = 60

    public init() {}

    /// The step for these sessions, or nil when there is nothing to say.
    /// `running` says whether the phone has an activity kilod can update.
    /// `mark` gives, for a session that waits, the mark of a screen one tap can answer, or nil.
    public mutating func next(_ sessions: [RemoteSession], running: Bool, at time: Date,
                              mark: (String) -> String? = { _ in nil }) -> APNs.Step? {
        var state = RemoteActivity(sessions)
        let now = Self.states(sessions)
        if let shown = latest, now[shown.session] != shown.value.state { latest = nil }
        // The session moved on before Apple took the alert: it no longer says anything true.
        if let held = pending, now[held.session] != held.state { pending = nil }
        // A session that waits for the person outranks one that finished: a finish never
        // replaces a waiting alert that still holds.
        if let fresh = alert(for: sessions, now: now, mark: mark), pending?.state != .waiting || fresh.state == .waiting { pending = fresh }
        let due = alertedAt.map { time.timeIntervalSince($0) >= Self.alertGap } ?? true
        let alert = due ? pending?.alert : nil
        if alert != nil, let pending { latest = (pending.session, pending.latest) }
        state.latest = latest?.value
        if !running { shown = nil }
        idleSince = state.active ? nil : (idleSince ?? time)
        guard running else {
            // No activity to show it in: an alert from an idle hour must not ride a start later.
            guard state.active else { pending = nil; return nil }
            return .start(state, alert ?? APNs.Alert(title: "Claude Code", body: Self.summary(state), sound: false))
        }
        if let idleSince, time.timeIntervalSince(idleSince) >= Self.linger { return .end(state) }
        guard state != shown || alert != nil else { return nil }
        return .update(state, alert)
    }

    /// A new activity knows nothing yet: the next step sends the whole state.
    public mutating func forget() {
        shown = nil
    }

    /// Apple took the step. Only a step that carried the pending alert clears it: an end, or a
    /// step sent while the alert waited for its gap, leaves it for the next step.
    public mutating func sent(_ step: APNs.Step, at time: Date) {
        let carried: APNs.Alert?
        switch step {
        case .start(_, let alert): carried = alert
        case .update(_, let alert): carried = alert
        case .end: carried = nil
        }
        alerted(carried, at: time)
        switch step {
        case .start(let state, _), .update(let state, _): shown = state
        case .end: shown = nil
        }
    }

    /// Apple took an alert, even in a step for an activity the phone has since replaced:
    /// the person heard it, so it must not sound again.
    public mutating func alerted(_ alert: APNs.Alert?, at time: Date) {
        guard let alert, alert == pending?.alert else { return }
        pending = nil
        alertedAt = time
    }

    private static func states(_ sessions: [RemoteSession]) -> [String: RemoteActivity.State] {
        Dictionary(sessions.map { ($0.id, $0.waiting ? RemoteActivity.State.waiting : $0.working ? .working : .idle) },
                   uniquingKeysWith: { first, _ in first })
    }

    private mutating func alert(for sessions: [RemoteSession], now: [String: RemoteActivity.State],
                                mark: (String) -> String?) -> Pending? {
        defer { seen = now }
        guard let seen else { return nil }
        let raised: (RemoteSession, RemoteActivity.State, String)? =
            if let waits = sessions.first(where: { now[$0.id] == .waiting && seen[$0.id] != .waiting }) {
                (waits, .waiting, "等你回覆")
            } else if let done = sessions.first(where: { now[$0.id] == .idle && seen[$0.id] == .working }) {
                (done, .idle, "完成了")
            } else { nil }
        guard let (session, state, fallback) = raised else { return nil }
        let latest = RemoteActivity.Latest(name: session.name, state: state, session: session.id,
                                           seen: state == .waiting ? mark(session.id) : nil)
        return Pending(alert: APNs.Alert(title: latest.name, body: fallback), session: session.id, state: state, latest: latest)
    }

    static func summary(_ state: RemoteActivity) -> String {
        state.waiting > 0 ? "\(state.waiting) 個等你回覆" : "\(state.rows.filter { $0.state == .working }.count) 個工作中"
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
