import Foundation

/// A Claude Code session on the Mac, as the phone lists it.
public struct RemoteSession: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    /// The status in words, like "Working" or "Needs you".
    public let status: String
    public let working: Bool
    public let waiting: Bool
    /// When the status last changed, in milliseconds since 1970.
    public let since: Double

    public init(id: String, name: String, status: String, working: Bool, waiting: Bool, since: Double) {
        self.id = id
        self.name = name
        self.status = status
        self.working = working
        self.waiting = waiting
        self.since = since
    }

    public init(_ agent: Agent) {
        self.init(id: agent.id, name: agent.name, status: agent.status.label,
                  working: agent.status == .working, waiting: agent.status.isWaiting, since: agent.since)
    }
}

/// One row of a session's conversation.
public struct RemoteMessage: Codable, Equatable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
        /// A tool Claude used: its name and what it was for, one line.
        case tool
    }

    public let id: String
    public let role: Role
    public let text: String

    public init(id: String, role: Role, text: String) {
        self.id = id
        self.role = role
        self.text = text
    }
}

public struct RemoteHistory: Codable, Equatable, Sendable {
    public let messages: [RemoteMessage]

    public init(messages: [RemoteMessage]) {
        self.messages = messages
    }
}

/// What the phone posts to send a message.
public struct RemoteSend: Codable, Equatable, Sendable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

/// What the phone may ask the Mac for.
public enum RemoteRoute: Equatable, Sendable {
    case list
    case create
    case history(String)
    case send(String)

    /// Nil for anything else. A session is named by its id alone, and the id
    /// must be a UUID: the Mac finds the pane and the transcript itself.
    public init?(method: String, path: String) {
        let parts = path.split(separator: "?", maxSplits: 1).first?.split(separator: "/").map(String.init) ?? []
        switch (method, parts.count) {
        case ("GET", 1) where parts[0] == "sessions": self = .list
        case ("POST", 1) where parts[0] == "sessions": self = .create
        case ("GET", 3) where parts[0] == "sessions" && parts[2] == "messages" && Self.isID(parts[1]):
            self = .history(parts[1])
        case ("POST", 3) where parts[0] == "sessions" && parts[2] == "messages" && Self.isID(parts[1]):
            self = .send(parts[1])
        default: return nil
        }
    }

    private static func isID(_ text: String) -> Bool {
        UUID(uuidString: text) != nil
    }
}

/// One HTTP request, read from the bytes a connection has sent so far.
public struct RemoteRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    /// Header names in lower case.
    public let headers: [String: String]
    public let body: Data

    public enum Read: Equatable, Sendable {
        case more
        case bad
        case request(RemoteRequest)
    }

    /// The most a request may hold: a message is text typed on a phone.
    public static let limit = 64 * 1024

    public static func read(_ data: Data) -> Read {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > limit ? .bad : .more
        }
        let lines = String(decoding: data[data.startIndex..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3 else { return .bad }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .bad }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = headers["content-length"].flatMap(Int.init) ?? 0
        guard length >= 0, length <= limit else { return .bad }
        let body = data[split.upperBound...]
        guard body.count >= length else { return .more }
        return .request(RemoteRequest(method: String(first[0]), path: String(first[1]), headers: headers,
                                      body: Data(body.prefix(length))))
    }
}

/// Who may ask: the person's own devices on the tailnet, with the Mac's token.
public enum RemoteGate {
    /// The tailnet address and the owner's user id, from `tailscale status --json`.
    public static func home(status: Data) -> (address: String, owner: Int64)? {
        guard let object = try? JSONSerialization.jsonObject(with: status) as? [String: Any],
              let me = object["Self"] as? [String: Any],
              let owner = (me["UserID"] as? NSNumber)?.int64Value,
              let address = (me["TailscaleIPs"] as? [String])?.first(where: { $0.contains(".") })
        else { return nil }
        return (address, owner)
    }

    /// Whether the device `tailscale whois --json` describes is the owner's
    /// own: the same user, and not a tagged machine.
    public static func allows(whois: Data, owner: Int64) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: whois) as? [String: Any],
              let node = object["Node"] as? [String: Any],
              let user = (node["User"] as? NSNumber)?.int64Value
        else { return false }
        let tags = node["Tags"] as? [String] ?? []
        return user == owner && tags.isEmpty
    }

    /// Whether the request carries the token, compared in constant time.
    public static func holds(_ token: String, headers: [String: String]) -> Bool {
        guard !token.isEmpty, let given = headers["authorization"], given.hasPrefix("Bearer ") else { return false }
        let a = Array(given.dropFirst(7).utf8), b = Array(token.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
