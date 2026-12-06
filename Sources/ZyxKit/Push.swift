import Foundation

// What the phone and kilod share for the Live Activity: the sessions it
// shows, and the tokens the phone hands kilod so kilod can reach it
// through Apple. Only tab titles and states leave the tailnet this way,
// never a dialog, a command or a conversation.

/// The Live Activity's content: the sessions that need the person first.
public struct RemoteActivity: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case waiting, working, idle
    }

    public struct Row: Codable, Hashable, Sendable {
        public let name: String
        public let state: State
        /// When the state began, in milliseconds since 1970.
        public let since: Double

        public init(name: String, state: State, since: Double) {
            self.name = name
            self.state = state
            self.since = since
        }
    }

    /// The session that just finished or began to wait. While there is one, the activity shows it alone:
    /// the person wants to know which one. Its title only: a push leaves the tailnet.
    public struct Latest: Codable, Hashable, Sendable {
        public let name: String
        public let state: State
        /// The session's id: an answer goes to this session and no other of the same name.
        /// A random id, it says nothing of the work.
        public var session: String?
        /// While it waits on a dialog one tap can answer (allow or deny), the mark of the screen
        /// that dialog is on. kilod takes the tap only while the screen still has this mark,
        /// so it never answers a dialog that came after. A hash: no word of the dialog leaves.
        public var seen: String?

        public init(name: String, state: State, session: String? = nil, seen: String? = nil) {
            self.name = RemoteActivity.cut(name)
            self.state = state
            self.session = session
            self.seen = seen
        }

        /// Whether the Lock Screen shows Yes and No for it.
        public var answerable: Bool { state == .waiting && session != nil && seen != nil }
    }

    /// At most `most`, waiting first, then working, each oldest first.
    public var rows: [Row]
    public var latest: Latest?
    /// How many sessions wait, counting those past `most`.
    public var waiting: Int

    /// Rows past this many are left out: Apple takes 4 KB per push.
    public static let most = 4
    /// A longer tab title is cut, by characters and by UTF-8 bytes, so four rows
    /// and an alert stay well under Apple's 4 KB whatever the script.
    public static let longestName = 40
    public static let heaviestName = 120

    public static func cut(_ name: String) -> String {
        var name = String(name.prefix(longestName))
        while name.utf8.count > heaviestName { name.removeLast() }
        return name
    }

    public init(rows: [Row], waiting: Int, latest: Latest? = nil) {
        self.rows = rows
        self.waiting = waiting
        self.latest = latest
    }

    public init(_ sessions: [RemoteSession]) {
        let rows = sessions.map { session in
            Row(name: Self.cut(session.name),
                state: session.waiting ? .waiting : session.working ? .working : .idle,
                since: session.since)
        }
        // Which four are shown: waiting, then working, then idle. The phone orders them for the eye.
        let order: [State: Int] = [.waiting: 0, .working: 1, .idle: 2]
        self.rows = Array(rows.sorted { (order[$0.state]!, $0.since) < (order[$1.state]!, $1.since) }.prefix(Self.most))
        waiting = rows.filter { $0.state == .waiting }.count
    }

    /// Something still runs or waits.
    public var active: Bool {
        rows.contains { $0.state != .idle }
    }

    /// What a tap on the activity opens: the conversation of the row with this name.
    /// The push carries titles only, so the phone finds the session by its title.
    public static func link(to name: String?) -> URL {
        var parts = URLComponents()
        parts.scheme = "kilo"
        parts.host = "remote"
        if let name { parts.queryItems = [URLQueryItem(name: "session", value: name)] }
        return parts.url!
    }

    /// The title a tap asks to open; nil for any other link.
    public static func opening(_ url: URL) -> String?? {
        guard url.scheme == "kilo", url.host == "remote" else { return nil }
        return .some(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "session" }?.value)
    }

    /// The session a row names: a waiting one first, as the activity lists them.
    public static func session(named name: String, in sessions: [RemoteSession]) -> RemoteSession? {
        let named = sessions.filter { cut($0.name) == name }
        return named.first(where: \.waiting) ?? named.first(where: \.working) ?? named.first
    }
}

/// The tokens the phone registers. Each is optional: the phone sends what it has.
public struct RemotePushTokens: Codable, Equatable, Sendable {
    /// Starts a Live Activity while the app is not running.
    public var start: String?
    /// Updates and ends the Live Activity that runs now.
    public var activity: String?
    /// The phone has no Live Activity running: it ended, was dismissed, or the app was
    /// reinstalled. kilod forgets the activity token and starts a new one when needed.
    public var none: Bool?
    /// The zyx app's device token, for Kilo's messages as plain notifications. It comes alone: its
    /// `sandbox` is the zyx app's, and says nothing of the Live Activity's.
    public var alert: String?
    /// A development build talks to Apple's sandbox host.
    public var sandbox: Bool
    /// When the phone got this token, in milliseconds since 1970. 2 requests may reach kilod
    /// out of order; kilod keeps the newer and drops the older. Nil from an older phone app.
    public var order: Double?

    public init(start: String? = nil, activity: String? = nil, none: Bool? = nil, alert: String? = nil, sandbox: Bool,
                order: Double? = nil) {
        self.start = start
        self.activity = activity
        self.none = none
        self.alert = alert
        self.sandbox = sandbox
        self.order = order
    }

    /// Whether this is older than what kilod took last for the same kind.
    public func older(than last: Double?) -> Bool {
        guard let order, let last else { return false }
        return order < last
    }

    /// Apple's tokens are hex; anything else, or a very long one, is refused.
    public static let longest = 512

    public var valid: Bool {
        if let alert { return start == nil && activity == nil && none == nil && Self.isToken(alert) }
        return (start != nil || activity != nil || none == true) && !(none == true && activity != nil)
            && [start, activity].allSatisfy { $0.map(Self.isToken) ?? true }
    }

    public static func isToken(_ text: String) -> Bool {
        (16...longest).contains(text.count) && text.count % 2 == 0
            && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

extension Data {
    /// Lower-case hex, as the phone sends a token.
    public var hex: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
