import Foundation

/// Which device the person is at, as Kilo.app on the Mac tells kilod, and where a message of Kilo's goes from that:
/// the Mac in use shows it there, so the iPhone stays quiet; with nobody at the Mac it goes to the iPhone as before.
///
/// The iPhone app reports nothing: in front it shows no notification of its own, so no rule here changes for it.
public struct MacPresence: Codable, Equatable, Sendable {
    /// Seconds since the person last touched the Mac's keyboard, mouse or trackpad (the HID system's own count, so
    /// stickd's synthetic events never count as the person).
    public var idle: Double
    /// Kilo's window is in front with the home tab on screen: a message there is seen as it comes.
    public var front: Bool
    /// When kilod heard it.
    public var at: Date

    public init(idle: Double, front: Bool, at: Date) {
        self.idle = idle
        self.front = front
        self.at = at
    }

    /// How long a report holds: the Mac reports every 20 seconds, so one that stops (asleep, quit, off the network)
    /// is gone within a minute.
    public static let lifetime: TimeInterval = 60
    /// Idle longer than this and the person is not at the Mac.
    public static let away: TimeInterval = 180

    /// Whether the person is at the Mac `now`: a fresh report with recent input.
    public func inUse(at now: Date) -> Bool {
        now.timeIntervalSince(at) <= Self.lifetime && idle + max(0, now.timeIntervalSince(at)) <= Self.away
    }
}

public enum PushRoute: Equatable, Sendable {
    /// Send it to the iPhone now.
    case phone
    /// Hold it back: the person is at the Mac, which shows it.
    case hold
}

/// What becomes of a message held back from the iPhone.
public enum HeldFate: Equatable, Sendable {
    /// Still held: the person is at the Mac and has not seen it yet.
    case keep
    /// Seen on the Mac: never sent to the iPhone.
    case seen
    /// Sent to the iPhone after all: the Mac went idle or silent, or nobody looked within `PushRules.patience`.
    case phone
}

public enum PushRules {
    /// How long a message held back waits to be seen on the Mac before it goes to the iPhone anyway.
    public static let patience: TimeInterval = 180

    /// Where a message goes the moment it is said.
    public static func route(mac: MacPresence?, now: Date) -> PushRoute {
        guard let mac, mac.inUse(at: now) else { return .phone }
        return .hold
    }

    /// A message held since `held`: seen once a report made after it says the home tab is in front while the person
    /// is at the Mac; sent to the iPhone once the Mac is not in use, or after `patience`.
    public static func fate(held: Date, mac: MacPresence?, now: Date) -> HeldFate {
        if let mac, mac.at >= held, mac.front, mac.inUse(at: mac.at) { return .seen }
        guard let mac, mac.inUse(at: now) else { return .phone }
        return now.timeIntervalSince(held) >= patience ? .phone : .keep
    }
}
