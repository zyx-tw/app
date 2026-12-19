import Foundation

/// The token the iPhone app hands kilod so kilod can reach it through Apple: Kilo's messages and questions arrive
/// as notifications. On the wire it is `{"alert": "<hex>", "sandbox": <bool>, "order": <ms>}`.
public struct RemoteDeviceToken: Codable, Equatable, Sendable {
    /// Apple's device token, lower-case hex.
    public var alert: String
    /// A development build talks to Apple's sandbox host.
    public var sandbox: Bool
    /// When the phone got this token, in milliseconds since 1970. 2 requests may reach kilod out of order;
    /// kilod keeps the newer and drops the older.
    public var order: Double?
    /// The app has the notification service extension that does Kilo's phone jobs (issue #371): kilod wakes it
    /// with a quiet visible push (`APNs.jobs`), which Apple does not hold back, instead of a background one.
    public var jobs: Bool?

    public init(alert: String, sandbox: Bool, order: Double? = nil, jobs: Bool? = nil) {
        self.alert = alert
        self.sandbox = sandbox
        self.order = order
        self.jobs = jobs
    }

    /// Whether this is older than what kilod took last.
    public func older(than last: Double?) -> Bool {
        guard let order, let last else { return false }
        return order < last
    }

    /// Apple's tokens are hex; anything else, or a very long one, is refused.
    public static let longest = 512

    public var valid: Bool {
        (16...Self.longest).contains(alert.count) && alert.count % 2 == 0
            && alert.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

extension Data {
    /// Lower-case hex, as the phone sends a token.
    public var hex: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
