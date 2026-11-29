import CryptoKit
import Foundation

/// Apple's push service, as the Mac uses it for the phone's Live Activity.
public enum APNs {
    /// The app's bundle id with Apple's suffix for Live Activity pushes.
    public static let topic = "tw.zyx.app.push-type.liveactivity"
    /// The Swift type name of the phone's `ActivityAttributes`.
    public static let attributes = "SessionsAttributes"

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
    /// doubles from 30 seconds up to 15 minutes.
    public static func pause(status: Int, failures: Int) -> TimeInterval {
        if status == 403 { return 3600 }
        if (500...599).contains(status) { return 15 * 60 }
        return min(15 * 60, 30 * pow(2, Double(max(0, failures - 1))))
    }

    /// Apple's answers that mean the token is gone for good.
    public static func dropsToken(status: Int, body: Data) -> Bool {
        if status == 410 { return true }
        let reason = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reason"] as? String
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
    /// An alert Apple has not taken yet: it rides the next step until it does.
    private var pending: APNs.Alert?

    /// An activity with nothing running or waiting ends after this long.
    public static let linger: TimeInterval = 10 * 60

    public init() {}

    /// The step for these sessions, or nil when there is nothing to say.
    /// `running` says whether the phone has an activity the Mac can update.
    public mutating func next(_ sessions: [RemoteSession], running: Bool, at time: Date) -> APNs.Step? {
        let state = RemoteActivity(sessions)
        if let fresh = alert(for: sessions) { pending = fresh }
        let alert = pending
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

    /// Apple took the step.
    public mutating func sent(_ step: APNs.Step) {
        pending = nil
        switch step {
        case .start(let state, _), .update(let state, _): shown = state
        case .end: shown = nil
        }
    }

    private mutating func alert(for sessions: [RemoteSession]) -> APNs.Alert? {
        let now = Dictionary(sessions.map { ($0.id, $0.waiting ? RemoteActivity.State.waiting : $0.working ? .working : .idle) },
                             uniquingKeysWith: { first, _ in first })
        defer { seen = now }
        guard let seen else { return nil }
        if let waits = sessions.first(where: { now[$0.id] == .waiting && seen[$0.id] != .waiting }) {
            return APNs.Alert(title: RemoteActivity.cut(waits.name), body: "等你回覆")
        }
        if let done = sessions.first(where: { now[$0.id] == .idle && seen[$0.id] == .working }) {
            return APNs.Alert(title: RemoteActivity.cut(done.name), body: "完成了")
        }
        return nil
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
