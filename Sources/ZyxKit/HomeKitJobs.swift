import Foundation

/// The person's home accessories (HomeKit), for Kilo (issue #317). Kilo runs `kilo-home`, which queues a `HomeKitJob` on
/// kilo; the zyx app takes the queue with `GET /homekit` (`HomeKitQueue`), does each job on the phone and answers with
/// `POST /homekit` (`HomeKitResults`), the same way as `BluetoothJob`. The route is not `/home`, which is the home
/// conversation.
///
/// `list` reads the homes the person has: rooms, accessories with the characteristics of their services and the value
/// each holds now, and scenes. `set` writes one characteristic of one accessory. `scene` runs one scene. A home with
/// no accessory is a list with none, not an error.
///
/// HomeKit answers an app only while it is on screen (an app in the background gets `HMError` 80, "Missing entitlement
/// for API"), so the app does these jobs only in front; a job waits for that until its `until`.
public struct HomeKitJob: Codable, Equatable, Sendable {
    public var id: String
    public var op: HomeKitOp
    /// After this (seconds since 1970) the job is no longer handed out.
    public var until: Double
    /// `set`: the accessory, by the id a list printed.
    public var accessory: String?
    /// `set`: the characteristic of that accessory, by the id a list printed.
    public var characteristic: String?
    /// `set`: the value to write.
    public var value: HomeKitValue?
    /// `scene`: the scene, by the id a list printed.
    public var scene: String?

    public init(id: String, op: HomeKitOp, until: Double, accessory: String? = nil, characteristic: String? = nil,
                value: HomeKitValue? = nil, scene: String? = nil) {
        self.id = id
        self.op = op
        self.until = until
        self.accessory = accessory
        self.characteristic = characteristic
        self.value = value
        self.scene = scene
    }

    /// Whether the app may run it: each op carries what it needs and nothing of the others'.
    public var valid: Bool {
        guard UUID(uuidString: id) != nil, Agenda.isTime(until) else { return false }
        let ids = [accessory, characteristic, scene]
        guard ids.allSatisfy({ $0.map { UUID(uuidString: $0) != nil } ?? true }) else { return false }
        switch op {
        case .list:
            return ids.allSatisfy { $0 == nil } && value == nil
        case .set:
            guard accessory != nil, characteristic != nil, scene == nil, let value, value.valid else { return false }
            return true
        case .scene:
            return accessory == nil && characteristic == nil && value == nil && scene != nil
        }
    }
}

public enum HomeKitOp: String, Codable, Sendable {
    case list, set, scene
}

/// A characteristic's value: HomeKit's are booleans, numbers or strings (data and TLV values are left out).
public enum HomeKitValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case number(Double)
    case text(String)

    public init(from decoder: Decoder) throws {
        let one = try decoder.singleValueContainer()
        if let flag = try? one.decode(Bool.self) {
            self = .bool(flag)
        } else if let number = try? one.decode(Double.self) {
            self = .number(number)
        } else {
            self = .text(try one.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var one = encoder.singleValueContainer()
        switch self {
        case .bool(let flag): try one.encode(flag)
        case .number(let number): try one.encode(number)
        case .text(let text): try one.encode(text)
        }
    }

    var valid: Bool {
        switch self {
        case .bool: return true
        case .number(let number): return number.isFinite
        case .text(let text): return text.count <= HomeKitLimits.text
        }
    }
}

/// One characteristic of a service: a value to read and, when `writable`, to set.
public struct HomeKitTrait: Codable, Equatable, Sendable {
    public var id: String
    /// A short word for the standard kinds (`power`, `brightness`, `target_temperature`), else HomeKit's type UUID.
    public var kind: String
    /// HomeKit's description of it, in the phone's language.
    public var name: String?
    /// The value read now; absent when the accessory did not answer (`HomeKitAccessory.reachable`).
    public var value: HomeKitValue?
    public var writable: Bool
    /// HomeKit's format: `bool`, `int`, `float`, `string`, `uint8` and the other unsigned sizes.
    public var format: String?
    public var min: Double?
    public var max: Double?
    public var step: Double?
    /// `celsius`, `percentage`, `arcdegrees`, `lux`, `seconds`.
    public var unit: String?

    public init(id: String, kind: String, name: String? = nil, value: HomeKitValue? = nil, writable: Bool,
                format: String? = nil, min: Double? = nil, max: Double? = nil, step: Double? = nil,
                unit: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.value = value
        self.writable = writable
        self.format = format
        self.min = min
        self.max = max
        self.step = step
        self.unit = unit
    }

    var valid: Bool { UUID(uuidString: id) != nil && (value?.valid ?? true) && kind.count <= 64 }
}

/// One service of an accessory that the person can use (HomeKit's `isUserInteractive`): a light, an outlet, a sensor.
public struct HomeKitService: Codable, Equatable, Sendable {
    public var name: String
    /// A short word for the standard kinds (`lightbulb`, `outlet`, `thermostat`), else HomeKit's type UUID.
    public var kind: String
    public var traits: [HomeKitTrait]

    public init(name: String, kind: String, traits: [HomeKitTrait]) {
        self.name = name
        self.kind = kind
        self.traits = traits
    }

    var valid: Bool { traits.count <= HomeKitLimits.traits && traits.allSatisfy(\.valid) }
}

public struct HomeKitAccessory: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var room: String?
    /// Whether the phone reached it now; values of one that is not are absent.
    public var reachable: Bool
    /// HomeKit's category, as a short word (`lightbulb`, `outlet`, `bridge`).
    public var category: String?
    public var services: [HomeKitService]

    public init(id: String, name: String, room: String? = nil, reachable: Bool, category: String? = nil,
                services: [HomeKitService]) {
        self.id = id
        self.name = name
        self.room = room
        self.reachable = reachable
        self.category = category
        self.services = services
    }

    var valid: Bool {
        UUID(uuidString: id) != nil && services.count <= HomeKitLimits.services && services.allSatisfy(\.valid)
    }
}

/// A scene (HomeKit's action set): several writes the person put together in the Home app.
public struct HomeKitScene: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// `wake_up`, `sleep`, `home_departure`, `home_arrival` for the built-in ones, else `user`.
    public var kind: String?

    public init(id: String, name: String, kind: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

public struct HomeKitHome: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var primary: Bool
    public var rooms: [String]
    public var accessories: [HomeKitAccessory]
    public var scenes: [HomeKitScene]

    public init(id: String, name: String, primary: Bool, rooms: [String], accessories: [HomeKitAccessory],
                scenes: [HomeKitScene]) {
        self.id = id
        self.name = name
        self.primary = primary
        self.rooms = rooms
        self.accessories = accessories
        self.scenes = scenes
    }

    var valid: Bool {
        UUID(uuidString: id) != nil && accessories.count <= HomeKitLimits.accessories
            && scenes.count <= HomeKitLimits.scenes && accessories.allSatisfy(\.valid)
            && scenes.allSatisfy { UUID(uuidString: $0.id) != nil }
    }
}

/// Why a job was not done. A fixed word, so no name reaches kilod's log.
public enum HomeKitFailure: String, Codable, Sendable {
    /// The person has not allowed the app to use their home data, or turned it off in Settings.
    case notAllowed = "not_allowed"
    /// The phone does not know that accessory, characteristic or scene (removed, or the id is stale).
    case notFound = "not_found"
    /// `set`: the characteristic takes no writes.
    case notWritable = "not_writable"
    /// `set`: the value does not fit the characteristic (its format, or outside its minimum and maximum).
    case badValue = "bad_value"
    /// The accessory did not answer (off, out of range, or its hub is away).
    case unreachable
    /// HomeKit refused the write or the scene.
    case refused
    /// HomeKit did not load the homes, or the accessory did not answer, in time.
    case timeout
    case invalid
}

/// What the app did with one job: `homes` for `list`, nothing more for `set` and `scene`.
public struct HomeKitDone: Codable, Equatable, Sendable {
    public var job: String
    public var ok: Bool
    public var error: HomeKitFailure?
    public var homes: [HomeKitHome]?
    /// `set`: the value read back after the write, when the accessory gave one.
    public var value: HomeKitValue?

    public init(job: String, ok: Bool, error: HomeKitFailure? = nil, homes: [HomeKitHome]? = nil,
                value: HomeKitValue? = nil) {
        self.job = job
        self.ok = ok
        self.error = error
        self.homes = homes
        self.value = value
    }

    var valid: Bool {
        UUID(uuidString: job) != nil && ok == (error == nil) && (homes?.count ?? 0) <= HomeKitLimits.homes
            && (homes ?? []).allSatisfy(\.valid) && (value?.valid ?? true)
    }
}

/// `GET /homekit`: the jobs not yet done, oldest first.
public struct HomeKitQueue: Codable, Equatable, Sendable {
    public var jobs: [HomeKitJob]
    public init(jobs: [HomeKitJob]) { self.jobs = jobs }
    public static let most = 10
}

/// `POST /homekit`: the answers.
public struct HomeKitResults: Codable, Equatable, Sendable {
    public var done: [HomeKitDone]
    public init(done: [HomeKitDone]) { self.done = done }
    public var valid: Bool { (1...HomeKitQueue.most).contains(done.count) && done.allSatisfy(\.valid) }
    public static let limit = 2 * 1024 * 1024
}

public enum HomeKitLimits {
    public static let homes = 10
    public static let accessories = 300
    public static let services = 16
    public static let traits = 32
    public static let scenes = 100
    /// The longest string value read or written.
    public static let text = 256
}

/// HomeKit's standard types are the HomeKit Accessory Protocol's, as full UUIDs (`00000025-0000-1000-8000-0026BB765291`
/// is the power state). Kilo reads short words for the ones met most; any other keeps its UUID.
public enum HomeKitKinds {
    static let base = "-0000-1000-8000-0026BB765291"

    static func short(_ type: String) -> Int? {
        let type = type.uppercased()
        guard type.count == 36, type.hasSuffix(base) else { return nil }
        return Int(type.prefix(8), radix: 16)
    }

    static let traits: [Int: String] = [
        0x25: "power", 0x08: "brightness", 0x13: "hue", 0x2F: "saturation", 0xCE: "color_temperature",
        0x11: "current_temperature", 0x35: "target_temperature", 0x10: "humidity", 0xB0: "active",
        0x26: "outlet_in_use", 0x1D: "lock_current", 0x1E: "lock_target", 0x6D: "current_position",
        0x7C: "target_position", 0x22: "motion", 0x6A: "contact", 0x68: "battery", 0x0F: "heating_cooling_current",
        0x33: "heating_cooling_target", 0x6B: "light_level", 0x29: "rotation_speed", 0x95: "air_quality",
        0x0E: "door_current", 0x32: "door_target", 0x23: "name",
    ]

    static let services: [Int: String] = [
        0x43: "lightbulb", 0x47: "outlet", 0x49: "switch", 0x4A: "thermostat", 0x40: "fan", 0xB7: "fan",
        0x45: "lock", 0x8C: "window_covering", 0x8A: "temperature_sensor", 0x82: "humidity_sensor",
        0x85: "motion_sensor", 0x80: "contact_sensor", 0xBB: "air_purifier", 0x41: "garage_door", 0x96: "battery",
        0x84: "light_sensor", 0x8D: "air_quality_sensor",
    ]

    /// The short word for a characteristic type, else the type as HomeKit gave it.
    public static func trait(_ type: String) -> String { short(type).flatMap { traits[$0] } ?? type.uppercased() }

    /// The short word for a service type, else the type as HomeKit gave it.
    public static func service(_ type: String) -> String { short(type).flatMap { services[$0] } ?? type.uppercased() }

    /// Characteristics that only repeat what the list already says (the service's name).
    public static func shown(_ type: String) -> Bool { short(type) != 0x23 }
}

extension HomeKitTrait {
    /// The value to write, made to fit this characteristic's format and range; nil when it cannot fit. A boolean takes
    /// true or false, or the numbers 1 and 0; an integer format takes a whole number; a number is never moved into the
    /// range, since a light at 100 when 150 was asked is not what the person asked for.
    public func fit(_ value: HomeKitValue) -> HomeKitValue? {
        guard value.valid else { return nil }
        switch format ?? "" {
        case "bool":
            switch value {
            case .bool: return value
            case .number(let number) where number == 0 || number == 1: return .bool(number == 1)
            default: return nil
            }
        case "string":
            if case .text = value { return value }
            return nil
        case "int", "uint8", "uint16", "uint32", "uint64":
            guard case .number(let number) = value, number == number.rounded(), inRange(number),
                  !format!.hasPrefix("u") || number >= 0 else { return nil }
            return value
        case "float":
            guard case .number(let number) = value, inRange(number) else { return nil }
            return value
        default:
            return nil
        }
    }

    private func inRange(_ number: Double) -> Bool {
        (min.map { number >= $0 } ?? true) && (max.map { number <= $0 } ?? true)
    }
}
