import Foundation

/// How long the iPhone was in use, as far as iOS lets it leave the phone. Screen Time's numbers per app and per
/// category stay inside the report extension, by Apple's design: it cannot write, send or share them. What can leave
/// is a threshold: the app's monitor extension (`DeviceActivityMonitor`) is told when the whole day's use passes each
/// step of `ScreenTimeMark.step` minutes, and keeps the step and when it was passed. On the wire it is
/// `POST /screentime` with `{"marks": [...]}`; `GET /screentime` answers `{"wanted": <bool>}`, whether Kilo has asked
/// yet, so the app asks the person for Screen Time only then.
public struct ScreenTimeUpload: Codable, Equatable, Sendable {
    public var marks: [ScreenTimeMark]
    public init(marks: [ScreenTimeMark]) { self.marks = marks }

    public static let most = 500

    public var valid: Bool { (1...Self.most).contains(marks.count) && marks.allSatisfy(\.valid) }
}

/// The day's use passed `minutes` at `at` (seconds since 1970). `day` is the day the schedule counted it in, in the
/// phone's time zone, `YYYY-MM-DD`. The same day and minutes again is the same mark.
public struct ScreenTimeMark: Codable, Equatable, Sendable {
    public var day: String
    public var minutes: Int
    public var at: Double

    public init(day: String, minutes: Int, at: Double) {
        self.day = day
        self.minutes = minutes
        self.at = at
    }

    /// The steps the monitor watches: every 15 minutes up to 16 hours.
    public static let step = 15
    public static let most = 16 * 60

    /// The event's name for a step, and back.
    public static func event(_ minutes: Int) -> String { "total-\(minutes)" }
    public static func minutes(event: String) -> Int? {
        guard event.hasPrefix("total-"), let value = Int(event.dropFirst(6)), value > 0, value % step == 0, value <= most
        else { return nil }
        return value
    }

    var valid: Bool {
        at.isFinite && at > 946_684_800 && at < 4_102_444_800 && minutes > 0 && minutes <= Self.most && minutes % Self.step == 0
            && day.count == 10 && day.allSatisfy { $0.isASCII && ($0.isNumber || $0 == "-") }
    }
}

/// `GET /screentime`.
public struct ScreenTimeState: Codable, Equatable, Sendable {
    public var wanted: Bool
    public init(wanted: Bool) { self.wanted = wanted }
}
