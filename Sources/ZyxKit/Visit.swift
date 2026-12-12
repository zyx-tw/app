import Foundation

/// The places the person stays at, as the iPhone's visit monitoring sees them, handed to kilod so Kilo can tell a
/// day as a timeline. On the wire it is `POST /visits` with `{"visits": [...]}`; `GET /visits` answers
/// `{"wanted": <bool>}`, whether Kilo has asked for them yet, so the app asks the person for location only then.
public struct VisitUpload: Codable, Equatable, Sendable {
    public var visits: [Visit]
    public init(visits: [Visit]) { self.visits = visits }

    /// The most visits one request holds: the app pages its queue to stay under `RemoteRequest.limit`.
    public static let most = 100

    public var valid: Bool { (1...Self.most).contains(visits.count) && visits.allSatisfy(\.valid) }
}

/// One visit. The system tells a visit twice: at arrival, with no departure yet, and again once the person leaves.
/// Both carry the same `id` (made by the app from the arrival), so the later one replaces the first. `arrival` or
/// `departure` is nil when the system does not know it. Times in seconds since 1970; `accuracy` in metres.
public struct Visit: Codable, Equatable, Sendable {
    public var id: String
    public var arrival: Double?
    public var departure: Double?
    public var lat: Double
    public var lon: Double
    public var accuracy: Double

    public init(id: String, arrival: Double?, departure: Double?, lat: Double, lon: Double, accuracy: Double) {
        self.id = id
        self.arrival = arrival
        self.departure = departure
        self.lat = lat
        self.lon = lon
        self.accuracy = accuracy
    }

    var valid: Bool {
        guard HealthSample.isID(id), arrival != nil || departure != nil,
              [arrival, departure].allSatisfy({ $0.map(HealthSample.isTime) ?? true }) else { return false }
        if let arrival, let departure, departure < arrival { return false }
        return lat.isFinite && abs(lat) <= 90 && lon.isFinite && abs(lon) <= 180
            && accuracy.isFinite && accuracy >= 0 && accuracy < 100_000
    }
}

/// `GET /visits`.
public struct VisitState: Codable, Equatable, Sendable {
    public var wanted: Bool
    public init(wanted: Bool) { self.wanted = wanted }
}
