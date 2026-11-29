import Foundation

/// A Claude Code session on the Mac, as the phone lists it.
public struct RemoteSession: Codable, Hashable, Identifiable, Sendable {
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
}

/// One row of a session's conversation.
public struct RemoteMessage: Codable, Equatable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
        /// A tool Claude used: its name and what it was for, one line.
        case tool
        /// A mark in the conversation, not words: where Claude Code compacted it.
        case note
    }

    public let id: String
    public let role: Role
    public let text: String
    /// True when the row is a picture, fetched by this row's id.
    public var image: Bool?

    public init(id: String, role: Role, text: String, image: Bool? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.image = image
    }
}

public struct RemoteHistory: Codable, Equatable, Sendable {
    public let messages: [RemoteMessage]
    /// The model that answered last, as Claude Code names it.
    public var model: String?
    /// The tokens the conversation held when it last answered.
    public var context: Int?

    public init(messages: [RemoteMessage], model: String? = nil, context: Int? = nil) {
        self.messages = messages
        self.model = model
        self.context = context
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
    /// A picture in a session's conversation, by the id of its row.
    case image(session: String, row: String)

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
        case ("GET", 4) where parts[0] == "sessions" && parts[2] == "images" && Self.isID(parts[1]) && Self.isRow(parts[3]):
            self = .image(session: parts[1], row: parts[3])
        default: return nil
        }
    }

    private static func isID(_ text: String) -> Bool {
        UUID(uuidString: text) != nil
    }

    /// A row's id: a record's UUID, then one or two small numbers.
    private static func isRow(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return (2...3).contains(parts.count) && isID(String(parts[0]))
            && parts.dropFirst().allSatisfy { !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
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
    /// The most its request line and headers may hold.
    public static let headLimit = 8 * 1024

    public static func read(_ data: Data) -> Read {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > headLimit ? .bad : .more
        }
        guard split.lowerBound - data.startIndex <= headLimit else { return .bad }
        let lines = String(decoding: data[data.startIndex..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3 else { return .bad }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .bad }
            let name = line[..<colon].lowercased()
            // "Content-Length : 5" is not the header it looks like.
            guard !name.isEmpty, !name.contains(where: \.isWhitespace) else { return .bad }
            // A header given twice has two readings: refuse it.
            guard headers[name] == nil else { return .bad }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // Only a plain body with a stated length: no chunks, no guessing.
        guard headers["transfer-encoding"] == nil else { return .bad }
        var length = 0
        if let stated = headers["content-length"] {
            guard !stated.isEmpty, stated.allSatisfy(\.isASCII), stated.allSatisfy(\.isNumber),
                  let value = Int(stated), value <= limit else { return .bad }
            length = value
        }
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
              object["BackendState"] as? String == "Running",
              let me = object["Self"] as? [String: Any],
              let owner = (me["UserID"] as? NSNumber)?.int64Value, owner > 0,
              let address = (me["TailscaleIPs"] as? [String])?.first(where: { $0.contains(".") })
        else { return nil }
        return (address, owner)
    }

    /// Whether the device `tailscale whois --json` describes is the owner's
    /// own phone or tablet: the same user, not a tagged machine, running
    /// iOS. A computer of the owner's is not enough: a router among them
    /// forwards its whole LAN under its own name.
    public static func allows(whois: Data, owner: Int64) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: whois) as? [String: Any],
              let node = object["Node"] as? [String: Any],
              let user = (node["User"] as? NSNumber)?.int64Value
        else { return false }
        let tags = node["Tags"] as? [String] ?? []
        let system = (node["Hostinfo"] as? [String: Any])?["OS"] as? String
        return owner > 0 && user == owner && tags.isEmpty && system == "iOS"
    }

    /// The most a message may hold, in UTF-8 bytes.
    public static let longest = 12_000

    /// The message as it may be typed into a terminal, or nil when it may
    /// not: empty, too long, or holding a control character. Escape and its
    /// kin could end the paste early and press keys of their own.
    public static func message(_ text: String) -> String? {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= longest else { return nil }
        let unsafe = text.unicodeScalars.contains { scalar in
            scalar != "\n" && scalar != "\t" && (scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value))
        }
        return unsafe ? nil : text
    }

    /// Whether the request carries the token, compared in constant time.
    public static func holds(_ token: String, headers: [String: String]) -> Bool {
        guard !token.isEmpty, let given = headers["authorization"], given.hasPrefix("Bearer ") else { return false }
        let a = Array(given.dropFirst(7).utf8), b = Array(token.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
