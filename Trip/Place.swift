import CoreLocation
import MapKit
import Foundation

/// One stop of a trip, as trip.zyx.tw stores it.
struct Place: Codable, Identifiable, Hashable {
    let id: String
    /// The planned day, YYYY-MM-DD, or nil while it is only saved.
    let day: String?
    let position: Int
    /// When to be there, HH:MM, or nil.
    let time: String?
    /// The name as written in the country.
    let name: String
    /// The name in Traditional Chinese, empty when it is the same.
    let nameZh: String
    let category: String
    let lat: Double
    let lng: Double
    let address: String
    let note: String
    /// Pictures of the place, https addresses.
    let photos: [String]
    /// A 24 pixel wide preview of each photo, base64, shown blurred until the photo arrives.
    let thumbs: [String]
    /// Its Google and Apple Maps pages, then its own site and others.
    let links: [Link]
    /// Who goes; nil or empty means everyone on the trip.
    var attendees: [Person]? = nil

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

    var emoji: String {
        switch category {
        case "airport": "✈️"
        case "hotel": "🏨"
        case "food": "🍜"
        case "cafe": "☕️"
        case "sweets": "🍰"
        case "shop": "🛍️"
        case "station": "🚉"
        default: "📍"
        }
    }
}

struct Trip: Codable {
    let id: String
    let title: String
    let places: [Place]

    /// The Tokyo trip copied from trip.zyx.tw, until the app reads it live.
    static let sample: Trip = {
        let url = Bundle.main.url(forResource: "sample-trip", withExtension: "json")!
        return try! JSONDecoder().decode(Trip.self, from: Data(contentsOf: url))
    }()
}
