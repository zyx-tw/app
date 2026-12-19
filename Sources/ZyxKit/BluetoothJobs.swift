import Foundation

/// Bluetooth around the person's iPhone (Core Bluetooth), for Kilo (issue #316). Kilo runs `kilo-bluetooth`, which
/// queues a `BluetoothJob` on kilo; the zyx app takes the queue with `GET /bluetooth` (`BluetoothQueue`), does each job
/// on the phone and answers with `POST /bluetooth` (`BluetoothResults`), the same way as `MusicJob`.
///
/// `scan` listens to what devices nearby advertise, and asks the system which devices it is connected to, without
/// connecting to any. `battery` connects to the devices Kilo names, one at a time, reads the Battery Service and
/// disconnects. Nothing is written to a device.
///
/// An app without a Core Bluetooth background mode can do nothing with Bluetooth while it is in the background, so the
/// app does these jobs only while it is on screen; a job waits for that until its `until`.
public struct BluetoothJob: Codable, Equatable, Sendable {
    public var id: String
    public var op: BluetoothOp
    /// After this (seconds since 1970) the job is no longer handed out.
    public var until: Double
    /// `scan`: how long to listen, in seconds.
    public var seconds: Int?
    /// `battery`: the devices, by the ids a scan printed.
    public var devices: [String]?

    public init(id: String, op: BluetoothOp, until: Double, seconds: Int? = nil, devices: [String]? = nil) {
        self.id = id
        self.op = op
        self.until = until
        self.seconds = seconds
        self.devices = devices
    }

    /// Whether the app may run it: each op carries what it needs and nothing of the other's.
    public var valid: Bool {
        guard UUID(uuidString: id) != nil, Agenda.isTime(until) else { return false }
        switch op {
        case .scan:
            guard devices == nil, let seconds, BluetoothRadio.seconds.contains(seconds) else { return false }
            return true
        case .battery:
            guard seconds == nil, let devices, (1...BluetoothRadio.batteryMost).contains(devices.count),
                  Set(devices).count == devices.count, devices.allSatisfy({ UUID(uuidString: $0) != nil })
            else { return false }
            return true
        }
    }
}

public enum BluetoothOp: String, Codable, Sendable {
    case scan, battery
}

/// One device as the phone saw it. Core Bluetooth gives each device an id of the phone's own making (`identifier`),
/// which stays the same on this phone but is not the device's address.
public struct BluetoothDevice: Codable, Equatable, Sendable {
    public var id: String
    /// The name the device gives, when it gives one.
    public var name: String?
    /// The strongest signal heard, in dBm (about -30 next to the phone, -90 at the edge of range).
    public var rssi: Int?
    /// Whether it takes connections (from its advertisement).
    public var connectable: Bool?
    /// Already connected to the phone, by the system or another app.
    public var connected: Bool?
    /// The service UUIDs it advertised or the system matched it by, as Core Bluetooth writes them (`180F`).
    public var services: [String]?
    /// The Bluetooth SIG company id from its manufacturer data (76 is Apple).
    public var maker: Int?
    /// Battery level in percent, when it gave one.
    public var battery: Int?
    /// `battery`: why there is no level.
    public var error: BluetoothFailure?

    public init(id: String, name: String? = nil, rssi: Int? = nil, connectable: Bool? = nil, connected: Bool? = nil,
                services: [String]? = nil, maker: Int? = nil, battery: Int? = nil, error: BluetoothFailure? = nil) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.connectable = connectable
        self.connected = connected
        self.services = services
        self.maker = maker
        self.battery = battery
        self.error = error
    }

    var valid: Bool {
        UUID(uuidString: id) != nil && (battery.map { (0...100).contains($0) } ?? true)
            && (name.map { $0.count <= 248 } ?? true) && (services?.count ?? 0) <= 64
    }
}

/// Why a job, or one device of a `battery` job, was not done. A fixed word, so no name reaches kilod's log.
public enum BluetoothFailure: String, Codable, Sendable {
    /// The person has not allowed Bluetooth for the app, or turned it off in Settings.
    case notAllowed = "not_allowed"
    /// Bluetooth is off on the phone.
    case off
    /// This phone has no Bluetooth Low Energy (or it is resetting).
    case unavailable
    /// `battery`: the phone does not know that device (out of range, or the id is from another phone).
    case notFound = "not_found"
    /// `battery`: the device did not answer the connection in time.
    case timeout
    /// `battery`: connected, but the device has no Battery Service.
    case noBattery = "no_battery"
    /// `battery`: the device refused the connection or the read.
    case refused
    case invalid
}

/// What the app did with one job.
public struct BluetoothDone: Codable, Equatable, Sendable {
    public var job: String
    public var ok: Bool
    public var error: BluetoothFailure?
    public var devices: [BluetoothDevice]?

    public init(job: String, ok: Bool, error: BluetoothFailure? = nil, devices: [BluetoothDevice]? = nil) {
        self.job = job
        self.ok = ok
        self.error = error
        self.devices = devices
    }

    var valid: Bool {
        UUID(uuidString: job) != nil && ok == (error == nil) && (devices?.count ?? 0) <= BluetoothRadio.most
            && (devices ?? []).allSatisfy(\.valid)
    }
}

/// `GET /bluetooth`: the jobs not yet done, oldest first.
public struct BluetoothQueue: Codable, Equatable, Sendable {
    public var jobs: [BluetoothJob]
    public init(jobs: [BluetoothJob]) { self.jobs = jobs }
    public static let most = 10
}

/// `POST /bluetooth`: the answers.
public struct BluetoothResults: Codable, Equatable, Sendable {
    public var done: [BluetoothDone]
    public init(done: [BluetoothDone]) { self.done = done }
    public var valid: Bool { (1...BluetoothQueue.most).contains(done.count) && done.allSatisfy(\.valid) }
    public static let limit = 1024 * 1024
}

public enum BluetoothRadio {
    /// How long a scan may listen.
    public static let seconds = 2...20
    /// The most devices one answer holds (the strongest first).
    public static let most = 300
    /// The most devices one `battery` connects to.
    public static let batteryMost = 10
}
