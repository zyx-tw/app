import Foundation

/// How the person moved, as the iPhone's motion coprocessor sees it (CoreMotion's `CMMotionActivityManager`),
/// handed to kilod so Kilo can tell a day as a timeline. On the wire it is `POST /motion` with
/// `{"changes": [...]}`; `GET /motion` answers `{"wanted": <bool>}`, whether Kilo has asked for it yet, so the app
/// asks the person for Motion & Fitness only then.
///
/// The phone sends the system's changes as they are, and `kilo-motion` on kilo turns them into spans: a rule for
/// spans can then change without a new build on the phone.
public struct MotionUpload: Codable, Equatable, Sendable {
    public var changes: [MotionChange]
    public init(changes: [MotionChange]) { self.changes = changes }

    /// The most changes one request holds: the app pages what it read to stay under `RemoteRequest.limit`.
    public static let most = 500

    public var valid: Bool { (1...Self.most).contains(changes.count) && changes.allSatisfy(\.valid) }
}

/// One change of the system's motion activity: from `start` on, the flags in `kinds` hold, until the next change.
/// The flags are not exclusive (a car at a red light is `automotive` and `stationary`), and none at all means moving
/// in a way the system does not name. `confidence` is the system's: 0 low, 1 medium, 2 high.
/// `start` is in seconds since 1970, and names a change: the same start sent again is the same change.
public struct MotionChange: Codable, Equatable, Sendable {
    public var start: Double
    public var kinds: [String]
    public var confidence: Int

    public init(start: Double, kinds: [String], confidence: Int) {
        self.start = start
        self.kinds = kinds
        self.confidence = confidence
    }

    /// The flags of `CMMotionActivity`, by their names there.
    public static let names: Set<String> = ["stationary", "walking", "running", "automotive", "cycling", "unknown"]

    var valid: Bool {
        HealthSample.isTime(start) && (0...2).contains(confidence) && kinds.count <= Self.names.count
            && Set(kinds).count == kinds.count && kinds.allSatisfy(Self.names.contains)
    }
}

/// `GET /motion`.
public struct MotionState: Codable, Equatable, Sendable {
    public var wanted: Bool
    public init(wanted: Bool) { self.wanted = wanted }
}
