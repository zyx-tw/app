import CoreLocation
import MapKit
import Foundation

/// One stop of a trip, as trip.zyx.tw stores it.
struct Place: Decodable, Identifiable, Hashable {
    let id: String
    /// The planned day, YYYY-MM-DD, or nil while it is only saved.
    let day: String?
    let position: Int
    /// When to be there, HH:MM, or nil.
    let time: String?
    /// For a stay, the check-out day, YYYY-MM-DD; nil for everything else.
    let until: String?
    /// The name as written in the country.
    let name: String
    /// The name in Traditional Chinese, empty when it is the same.
    let nameZh: String
    let category: String
    /// The emoji trip.zyx.tw picks from the dish; nil from a server that does not send it.
    private let dish: String?
    let lat: Double
    let lng: Double
    let address: String
    let note: String
    /// Why the place may disappoint, with its source, in one line; empty for none.
    let warning: String
    /// Pictures of the place, https addresses.
    let photos: [String]
    /// A 24 pixel wide preview of each photo, base64, shown blurred until the photo arrives.
    let thumbs: [String]
    /// Its Google and Apple Maps pages, then its own site and others.
    let links: [Link]
    /// Who goes; nil or empty means everyone on the trip.
    var attendees: [Person]? = nil
    /// For a saved place: everyone on the trip who saved it. Nil on a planned place.
    var savers: [Person]? = nil

    private enum CodingKeys: String, CodingKey {
        case id, day, position, time, until, name, nameZh, category, lat, lng, address, note, warning, photos, attendees, savers
        case url, pages, googlePlaceId, applePlaceId
        case dish = "emoji"
    }

    /// Reads a place as the trip.zyx.tw API sends it, building the links the way the site does.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        day = try c.decodeIfPresent(String.self, forKey: .day)
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
        time = try c.decodeIfPresent(String.self, forKey: .time)
        until = try c.decodeIfPresent(String.self, forKey: .until)
        name = try c.decode(String.self, forKey: .name)
        nameZh = try c.decodeIfPresent(String.self, forKey: .nameZh) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        dish = try c.decodeIfPresent(String.self, forKey: .dish).flatMap { $0.isEmpty ? nil : $0 }
        lat = try c.decode(Double.self, forKey: .lat)
        lng = try c.decode(Double.self, forKey: .lng)
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        warning = try c.decodeIfPresent(String.self, forKey: .warning) ?? ""
        photos = try c.decodeIfPresent([String].self, forKey: .photos) ?? []
        thumbs = []
        attendees = try c.decodeIfPresent([Person].self, forKey: .attendees)
        savers = try c.decodeIfPresent([Person].self, forKey: .savers)

        var links: [Link] = []
        func query(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(["&", "=", "+"])) ?? s }
        if let g = try c.decodeIfPresent(String.self, forKey: .googlePlaceId), !g.isEmpty {
            links.append(Link(label: "Google", url: "https://www.google.com/maps/search/?api=1&query=\(query(name))&query_place_id=\(query(g))"))
        }
        if let a = try c.decodeIfPresent(String.self, forKey: .applePlaceId), !a.isEmpty {
            links.append(Link(label: "Apple", url: "https://maps.apple.com/place?place-id=\(query(a))"))
        }
        let pages = try c.decodeIfPresent([Link].self, forKey: .pages) ?? []
        if let url = try c.decodeIfPresent(String.self, forKey: .url), !url.isEmpty, !pages.contains(where: { $0.url == url }) {
            links.append(Link(label: "官網", url: url))
        }
        self.links = links + pages
    }

    /// Someone on the trip, as trip.zyx.tw names them.
    struct Person: Codable, Hashable {
        let id: String
        let name: String
    }

    struct Link: Codable, Hashable {
        let label: String
        let url: String
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    var location: CLLocation { .init(latitude: lat, longitude: lng) }
    var title: String { nameZh.isEmpty ? name : nameZh }
    /// The original name, shown under the title when it differs.
    var subtitle: String? { nameZh.isEmpty || nameZh == name ? nil : name }

    /// The dish's emoji from trip.zyx.tw, else the category's.
    var emoji: String { dish ?? Self.emoji(of: category) }

    /// The categories in the order trip.zyx.tw lists them.
    static let categories = ["sight", "park", "museum", "food", "yakiniku", "bar", "cafe", "sweets", "shop", "onsen", "hotel", "station", "airport", "toilet", "other"]
    static func order(of category: String) -> Int { categories.firstIndex(of: category) ?? categories.count }

    static func label(of category: String) -> String {
        switch category {
        case "sight": "景點"
        case "park": "公園"
        case "museum": "博物館"
        case "food": "餐廳"
        case "yakiniku": "燒肉"
        case "bar": "酒吧"
        case "cafe": "咖啡"
        case "sweets": "甜點"
        case "shop": "商店"
        case "onsen": "溫泉"
        case "hotel": "住宿"
        case "station": "車站"
        case "airport": "機場"
        case "toilet": "廁所"
        default: "其他"
        }
    }

    static func emoji(of category: String) -> String {
        switch category {
        case "sight": "⛩️"
        case "park": "🌳"
        case "museum": "🏛️"
        case "airport": "✈️"
        case "hotel": "🏨"
        case "food": "🍜"
        case "yakiniku": "🥩"
        case "bar": "🍺"
        case "cafe": "☕️"
        case "sweets": "🍰"
        case "shop": "🛍️"
        case "onsen": "♨️"
        case "station": "🚉"
        case "toilet": "🚻"
        default: "📍"
        }
    }
}

struct Trip: Decodable {
    let id: String
    let title: String
    let places: [Place]
    /// YYYY-MM-DD, nil or empty for a trip that covers an area.
    var startDate: String? = nil
    var endDate: String? = nil
    /// The user id the server read the trip as, to tell the person's own places apart.
    var you: String? = nil
    /// The people on the trip, the owner first; the about sheet finds the signed-in person's name here.
    var members: [Place.Person]? = nil

    /// Every day of the trip, YYYY-MM-DD.
    var days: [String] {
        guard let start = startDate, let end = endDate, !start.isEmpty else { return [] }
        var days: [String] = []
        var day = start
        while day <= end, days.count < 60 {
            days.append(day)
            guard let next = TripAPI.day(after: day) else { break }
            day = next
        }
        return days
    }

    /// A planned place only this person goes to: theirs to move or take off.
    func isMine(_ place: Place) -> Bool {
        guard let you, place.day != nil, let people = place.attendees else { return false }
        return people.map(\.id) == [you]
    }

    /// A saved place this person saved too.
    func savedByMe(_ place: Place) -> Bool {
        guard let you else { return false }
        return place.savers?.contains { $0.id == you } ?? false
    }

    /// The Tokyo trip copied from trip.zyx.tw, for previews.
    static let sample: Trip = {
        let url = Bundle.main.url(forResource: "sample-trip", withExtension: "json")!
        return try! JSONDecoder().decode(Trip.self, from: Data(contentsOf: url))
    }()
}
