import Foundation

/// What the zyx app reads from Apple Health and hands kilod, which keeps it on kilo for Kilo to answer from.
/// On the wire it is `POST /health` with `{"hours": [...], "samples": [...], "deleted": [...]}`; `GET /health`
/// answers `{"wanted": <bool>}`, whether Kilo has asked for it yet, so the app asks the person only once it is used.
///
/// Two shapes, by what the numbers are:
/// - Numbers (steps, heart rate, energy, weight and the rest of `HealthHourKind`) are an hour's statistics, which
///   Health itself takes from the iPhone and the Watch without counting twice. An hour sent again replaces the one
///   before.
/// - Sleep, workouts and mindful sessions are Health's own samples, each by its UUID, and the UUIDs Health has
///   deleted since.
public struct HealthUpload: Codable, Equatable, Sendable {
    public var hours: [HealthHour]
    public var samples: [HealthSample]
    public var deleted: [String]

    public init(hours: [HealthHour] = [], samples: [HealthSample] = [], deleted: [String] = []) {
        self.hours = hours
        self.samples = samples
        self.deleted = deleted
    }

    /// The most items one request holds: the app pages its uploads to stay under `RemoteRequest.limit`.
    public static let most = 120

    public var count: Int { hours.count + samples.count + deleted.count }

    /// Whether kilod may keep it: known kinds, real times and numbers, UUIDs as Health writes them.
    public var valid: Bool {
        (1...Self.most).contains(count) && hours.allSatisfy(\.valid) && samples.allSatisfy(\.valid)
            && deleted.allSatisfy(HealthSample.isID)
    }
}

/// What an hour holds, in the unit kilod keeps: steps; `heart`, `restingHeart`, `walkingHeart` in beats per minute;
/// `weight` in kg; `bodyFat` in percent; `bmi`; `height` in cm; `hrv` (SDNN) in ms; `activeEnergy` and
/// `basalEnergy` in kcal; `exercise` in minutes; `stand`, 1 when the person stood in that hour and 0 when not;
/// `distance` walked and run in metres; `flights` of stairs; `vo2max` in mL/(kg·min); `spo2` in percent;
/// `respiratory` in breaths per minute; `wristTemp`, the wrist in sleep, in °C.
public enum HealthHourKind: String, Codable, Sendable, CaseIterable {
    case steps, heart, weight, bodyFat, bmi, height, restingHeart, hrv, walkingHeart, activeEnergy, basalEnergy,
         exercise, stand, distance, flights, vo2max, spo2, respiratory, wristTemp

    /// Added up over the hour, carried in `sum`; every other kind is measured, carried in `min`, `avg` and `max`.
    public var summed: Bool {
        switch self {
        case .steps, .activeEnergy, .basalEnergy, .exercise, .stand, .distance, .flights: true
        default: false
        }
    }
}

/// One hour of a statistic. `start` is the hour's start in seconds since 1970. A summed kind carries `sum`; a
/// measured one `avg`, with `min` and `max` when Health has them.
public struct HealthHour: Codable, Equatable, Sendable {
    public var kind: HealthHourKind
    public var start: Double
    public var sum: Double?
    public var min: Double?
    public var avg: Double?
    public var max: Double?

    public init(kind: HealthHourKind, start: Double, sum: Double? = nil, min: Double? = nil, avg: Double? = nil, max: Double? = nil) {
        self.kind = kind
        self.start = start
        self.sum = sum
        self.min = min
        self.avg = avg
        self.max = max
    }

    var valid: Bool {
        HealthSample.isTime(start) && [sum, min, avg, max].allSatisfy { $0.map { $0.isFinite && $0 >= 0 && $0 < 1e7 } ?? true }
            && (kind.summed ? sum != nil : avg != nil)
    }
}

public enum HealthSampleKind: String, Codable, Sendable { case sleep, workout, mindful, food }

/// One sample of Health. For sleep, `value` is the stage (`inBed`, `awake`, `core`, `deep`, `rem`, `asleep`);
/// for a workout, the activity's raw number in `HKWorkoutActivityType`, as text, with `energy` in kilocalories
/// and `distance` in metres when Health has them; for a mindful session, `session`; for a food entry (a food
/// correlation, any app's), its name, with `nutrients` by `MealNutrient` raw value in that nutrient's unit and
/// `meal`, Kilo's id, when Kilo logged it. `source` is the bundle id of the app or device that wrote it.
public struct HealthSample: Codable, Equatable, Sendable {
    public var kind: HealthSampleKind
    public var id: String
    public var start: Double
    public var end: Double
    public var value: String
    public var source: String
    public var energy: Double?
    public var distance: Double?
    public var nutrients: [String: Double]?
    public var meal: String?

    public init(kind: HealthSampleKind, id: String, start: Double, end: Double, value: String, source: String,
                energy: Double? = nil, distance: Double? = nil, nutrients: [String: Double]? = nil, meal: String? = nil) {
        self.kind = kind
        self.id = id
        self.start = start
        self.end = end
        self.value = value
        self.source = source
        self.energy = energy
        self.distance = distance
        self.nutrients = nutrients
        self.meal = meal
    }

    public static let stages: Set<String> = ["inBed", "awake", "core", "deep", "rem", "asleep"]

    var valid: Bool {
        Self.isID(id) && Self.isTime(start) && Self.isTime(end) && start <= end && end - start < 7 * 86400
            && Self.fits(kind, value)
            && source.count <= 200 && source.allSatisfy { $0.isASCII && !$0.isWhitespace && !$0.isNewline }
            && [energy, distance].allSatisfy { $0.map { $0.isFinite && $0 >= 0 && $0 < 1e7 } ?? true }
            && (kind == .food || (nutrients == nil && meal == nil))
            && (nutrients ?? [:]).allSatisfy { key, value in MealNutrient(rawValue: key)?.fits(value) ?? false }
            && (meal.map(MealJob.isID) ?? true)
    }

    private static func fits(_ kind: HealthSampleKind, _ value: String) -> Bool {
        switch kind {
        case .sleep: stages.contains(value)
        case .workout: value.count <= 6 && UInt(value) != nil
        case .mindful: value == "session"
        case .food: MealJob.isName(value)
        }
    }

    /// A UUID as Health writes it: 36 characters of hex and dashes.
    public static func isID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil && id.count == 36
    }

    /// From 2000 to 2100.
    static func isTime(_ time: Double) -> Bool {
        time.isFinite && time > 946_684_800 && time < 4_102_444_800
    }
}

/// `GET /health`.
public struct HealthState: Codable, Equatable, Sendable {
    public var wanted: Bool
    public init(wanted: Bool) { self.wanted = wanted }
}
