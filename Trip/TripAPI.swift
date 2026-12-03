import CoreLocation
import Foundation

/// trip.zyx.tw, read as the signed-in person, or with the build's read-only token before sign-in.
enum TripAPI {
    static let base = URL(string: "https://trip.zyx.tw")!

    /// Set at build time from the Secrets.xcconfig that dev.sh writes; never in git.
    private static let readToken = Bundle.main.object(forInfoDictionaryKey: "TripReadToken") as? String ?? ""
    private static var token: String { Account.token ?? readToken }

    struct Failure: Error { let status: Int }

    private static func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        var url = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { Account.refused() }
        guard status == 200 else { throw Failure(status: status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Every trip the person may see.
    static func trips() async throws -> [TripsFound.Summary] {
        let list: TripsFound = try await get("api/trips", [:])
        return list.trips
    }

    static func trip(_ id: String) async throws -> Trip {
        try await get("api/trips/\(id)", [:])
    }

    /// The trip to open on launch: the area the person stands in, else the dated trip under way or coming next.
    static func start(_ trips: [TripsFound.Summary], at here: CLLocationCoordinate2D?) -> TripsFound.Summary? {
        if let here, let area = trips.first(where: { $0.contains(here) }) { return area }
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: timeZone, formatOptions: [.withFullDate])
        return trips.filter { !$0.startDate.isEmpty && $0.endDate >= today }.min { $0.startDate < $1.startDate }
    }

    /// Every saved place in every country, nearest first when `near` is given.
    static func saved(near: CLLocationCoordinate2D?) async throws -> [Place] {
        let found: SavedList = try await get("api/saved", near.map { ["near": "\($0.latitude),\($0.longitude)"] } ?? [:])
        return found.places
    }

    /// The posts shared to the inbox, newest first.
    static func shares() async throws -> [Share] {
        let found: ShareList = try await get("api/saved/shares", [:])
        return found.shares
    }

    /// A place photo as trip.zyx.tw keeps it: WebP at `width`, a few dozen KB instead of the original's hundreds.
    static func photoRequest(_ original: URL, width: Int = 800) -> URLRequest {
        var url = URLComponents(url: base.appending(path: "api/photo"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "u", value: original.absoluteString), URLQueryItem(name: "w", value: String(width))]
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func stations(south: Double, west: Double, north: Double, east: Double) async throws -> Stations {
        try await get("api/stations", ["bbox": "\(south),\(west),\(north),\(east)"])
    }

    // MARK: Changing a trip, as the signed-in person

    /// Sends a write; a body value of NSNull clears that field.
    private static func send(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { Account.refused() }
        guard (200..<300).contains(status) else { throw Failure(status: status) }
    }

    /// Puts a saved place on a day, for this person alone; it stays saved.
    static func plan(_ place: Place, on day: String, trip: String) async throws {
        try await send("POST", "api/trips/\(trip)/plan", ["place": place.id, "day": day])
    }

    /// Moves one of this person's own planned places to another day.
    static func move(_ place: Place, to day: String, trip: String) async throws {
        try await send("PATCH", "api/trips/\(trip)/plan/\(place.id)", ["day": day])
    }

    /// Takes one of this person's own planned places off the trip.
    static func drop(_ place: Place, trip: String) async throws {
        try await send("DELETE", "api/trips/\(trip)/plan/\(place.id)")
    }

    /// Saves a place someone on the trip saved, as this person's too.
    static func saveToo(_ place: Place, trip: String) async throws {
        try await send("POST", "api/trips/\(trip)/saved", ["place": place.id])
    }

    /// Takes a place off this person's saved places; the others who saved it keep it.
    static func unsave(_ place: Place) async throws {
        try await send("DELETE", "api/saved/\(place.id)")
    }

    /// The day after a YYYY-MM-DD day.
    static func day(after day: String) -> String? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = f.date(from: day), let next = calendar.date(byAdding: .day, value: 1, to: date) else { return nil }
        return f.string(from: next)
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

struct TripsFound: Decodable {
    struct Summary: Decodable, Identifiable {
        let id: String
        let title: String
        /// Both empty for a trip that covers an area instead of dates.
        let startDate: String
        let endDate: String
        /// The city the trip covers, or empty.
        let area: String?
        /// The area's box: south, west, north, east.
        let areaBox: [Double]?

        func contains(_ point: CLLocationCoordinate2D) -> Bool {
            guard let b = areaBox, b.count == 4 else { return false }
            return (b[0]...b[2]).contains(point.latitude) && (b[1]...b[3]).contains(point.longitude)
        }
    }

    let trips: [Summary]
}

struct SavedList: Decodable {
    let places: [Place]
}

struct ShareList: Decodable {
    let shares: [Share]
}

/// A post shared to the inbox, on its way to becoming saved places.
struct Share: Decodable, Identifiable, Hashable {
    let id: String
    let url: String
    let text: String
    /// waiting, reading, done or failed.
    let status: String
    /// Why it failed, or which places it skipped.
    let error: String
    /// The saved places it added.
    let places: [String]

    var isPending: Bool { status == "waiting" || status == "reading" }
}
