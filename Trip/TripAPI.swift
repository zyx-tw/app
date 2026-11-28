import CoreLocation
import Foundation

/// trip.zyx.tw, read with the app's read-only token.
enum TripAPI {
    static let base = URL(string: "https://trip.zyx.tw")!

    /// Set at build time from the Secrets.xcconfig that dev.sh writes; never in git.
    private static let token = Bundle.main.object(forInfoDictionaryKey: "TripReadToken") as? String ?? ""

    struct Failure: Error { let status: Int }

    private static func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        var url = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure(status: status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func stations(south: Double, west: Double, north: Double, east: Double) async throws -> Stations {
        try await get("api/stations", ["bbox": "\(south),\(west),\(north),\(east)"])
    }

    /// The trip's time zone: every time the app sends or shows is local to the trip.
    static let timeZone = TimeZone(identifier: "Asia/Tokyo")!

    /// day and time for a query, or nothing for now.
    private static func when(_ at: Date?) -> [String: String] {
        guard let at else { return [:] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let parts = f.string(from: at).split(separator: " ")
        return ["day": String(parts[0]), "time": String(parts[1])]
    }

    /// The date of an HH:MM the server sent for a search that started at `start`: the first such time not long before it.
    static func date(of clock: String, after start: Date) -> Date? {
        let hm = clock.split(separator: ":").compactMap { Int($0) }
        guard hm.count == 2 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let same = calendar.date(bySettingHour: hm[0], minute: hm[1], second: 0, of: start) else { return nil }
        // Past midnight the clock starts again; an hour of slack keeps a train just before the start on the same day.
        return same < start.addingTimeInterval(-3600) ? calendar.date(byAdding: .day, value: 1, to: same) : same
    }

    static func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, at: Date? = nil) async throws -> Route {
        try await get("api/route", ["from": "\(from.latitude),\(from.longitude)", "to": "\(to.latitude),\(to.longitude)"].merging(when(at)) { a, _ in a })
    }

    static func departures(from station: Stations.Station, at: Date? = nil) async throws -> [Departure] {
        let found: Departures = try await get(
            "api/departures", ["at": "\(station.lat),\(station.lng)", "name": station.name].merging(when(at)) { a, _ in a }
        )
        return found.departures
    }
}

struct Stations: Decodable {
    struct Station: Decodable, Hashable, Identifiable {
        var id: String { "\(name) \(lat) \(lng)" }
        let name: String
        let nameEn: String
        /// subway or train.
        let kind: String
        let lat: Double
        let lng: Double
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    }

    struct Exit: Decodable, Hashable {
        /// What the sign says, for example A3; empty when unknown.
        let label: String
        let lat: Double
        let lng: Double
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    }

    let stations: [Station]
    let exits: [Exit]
}

/// A line's status now, such as a delay.
struct LineAlert: Decodable, Hashable {
    /// Short, as the operator words it.
    let title: String
    let text: String
}

/// A walk, or the next transit trips, each made of walks and rides with their paths.
struct Route: Decodable {
    struct Segment: Decodable, Hashable {
        /// WALK, SUBWAY, RAIL, HIGHSPEED_RAIL, BUS and so on.
        let mode: String
        let name: String
        /// #rrggbb, or empty.
        let color: String
        let from: String
        let to: String
        let departs: String
        let arrives: String
        let line: [[Double]]
        var alert: LineAlert? = nil

        var isWalk: Bool { mode == "WALK" }
    }

    struct Trip: Decodable, Hashable {
        let minutes: Int
        let departs: String
        let arrives: String
        let transfers: Int
        let segments: [Segment]

        var rides: [Segment] { segments.filter { !$0.isWalk } }
        /// Each line status on the way, once.
        var alerts: [LineAlert] {
            rides.compactMap(\.alert).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
    }

    let mode: String
    let minutes: Int
    /// A walk's length.
    let meters: Int?
    /// The path of a walk, as [lng, lat].
    let line: [[Double]]?
    var trips: [Trip]?

    var isWalk: Bool { mode == "walk" }
    /// The parts of trip i, a walk being a single part.
    func parts(_ i: Int) -> [Segment] {
        if let trip = trips?[safe: i] { return trip.segments }
        return [Segment(mode: "WALK", name: "", color: "", from: "", to: "", departs: "", arrives: "", line: line ?? [])]
    }
}

struct Departures: Decodable {
    let departures: [Departure]
}

/// A train leaving a station.
struct Departure: Decodable, Hashable {
    /// HH:MM, as expected.
    let time: String
    /// HH:MM, as planned.
    let planned: String
    /// Minutes late when the timetable has live data.
    let delay: Int?
    let mode: String
    let line: String
    let color: String
    let headsign: String
    let track: String
    let alert: LineAlert?
}

extension [[Double]] {
    var coordinates: [CLLocationCoordinate2D] {
        compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
    }
}
