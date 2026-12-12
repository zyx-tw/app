import Foundation

/// The meals Kilo logs into Apple Health through the zyx app. Kilo runs `kilo-health meal add|remove`, which
/// queues a job on kilo; the app takes the queue with `GET /health/meals` (`MealQueue`), writes each job into
/// Health as one food entry, and answers with `POST /health/meals` (`MealResults`). kilod wakes the app with a
/// background push when a job is queued, and the app also takes the queue whenever it comes to the front or
/// Health wakes it.
///
/// A meal is named by Kilo's own id, so a job sent twice, or taken twice, still leaves one entry: the app first
/// removes whatever it wrote under that id, then writes the job's version. A job with a higher version for the
/// same id corrects the entry, and `remove` takes it out.
public struct MealJob: Codable, Equatable, Sendable {
    public var id: String
    public var version: Int
    public var remove: Bool
    public var name: String?
    /// When it was eaten, in seconds since 1970.
    public var time: Double?
    /// By `MealNutrient` raw value, in that nutrient's unit.
    public var nutrients: [String: Double]?

    public init(id: String, version: Int, remove: Bool = false, name: String? = nil, time: Double? = nil,
                nutrients: [String: Double]? = nil) {
        self.id = id
        self.version = version
        self.remove = remove
        self.name = name
        self.time = time
        self.nutrients = nutrients
    }

    /// Whether the app may write it: Kilo's id, and for an entry a name, a real time and known nutrients in range.
    public var valid: Bool {
        guard Self.isID(id), (1...100_000).contains(version) else { return false }
        if remove { return name == nil && time == nil && nutrients == nil }
        guard let name, Self.isName(name), let time, HealthSample.isTime(time), let nutrients, !nutrients.isEmpty
        else { return false }
        return nutrients.allSatisfy { key, value in MealNutrient(rawValue: key)?.fits(value) ?? false }
    }

    /// Kilo's id for a meal: 1 to 64 of letters, digits, `.`, `_` and `-`.
    public static func isID(_ id: String) -> Bool {
        (1...64).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// What the person would call it: 1 to 100 characters, on one line.
    public static func isName(_ name: String) -> Bool {
        (1...100).contains(name.count) && !name.allSatisfy(\.isWhitespace)
            && name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

/// What a meal holds, each in its unit: `energy` in kcal; `protein`, `carbs`, `fat`, `fiber`, `sugar` in g;
/// `sodium` and `caffeine` in mg; `water` in mL.
public enum MealNutrient: String, Codable, Sendable, CaseIterable {
    case energy, protein, carbs, fat, fiber, sugar, sodium, water, caffeine

    /// Below what no one meal reaches, to catch a unit mixed up.
    var most: Double {
        switch self {
        case .energy: 10_000
        case .protein, .carbs, .fat, .fiber, .sugar: 1_000
        case .sodium: 50_000
        case .water: 10_000
        case .caffeine: 2_000
        }
    }

    func fits(_ value: Double) -> Bool { value.isFinite && value >= 0 && value < most }
}

/// `GET /health/meals`: the jobs not yet done, oldest first, at most `MealQueue.most`.
public struct MealQueue: Codable, Equatable, Sendable {
    public var jobs: [MealJob]
    public init(jobs: [MealJob]) { self.jobs = jobs }
    public static let most = 50
}

/// What the app did with one job. `written` is true when Health holds the job's version (or, for `remove`, no
/// longer holds the meal). `error` says why not; a job the phone could not do yet (locked) is not answered, and
/// stays queued.
public struct MealDone: Codable, Equatable, Sendable {
    public var id: String
    public var version: Int
    public var written: Bool
    public var error: String?

    public init(id: String, version: Int, written: Bool, error: String? = nil) {
        self.id = id
        self.version = version
        self.written = written
        self.error = error
    }

    var valid: Bool {
        MealJob.isID(id) && (1...100_000).contains(version)
            && (error.map { $0.count <= 200 && $0.unicodeScalars.allSatisfy { !CharacterSet.newlines.contains($0) } } ?? true)
    }
}

/// `POST /health/meals`.
public struct MealResults: Codable, Equatable, Sendable {
    public var done: [MealDone]
    public init(done: [MealDone]) { self.done = done }
    public var valid: Bool { (1...MealQueue.most).contains(done.count) && done.allSatisfy(\.valid) }
}
