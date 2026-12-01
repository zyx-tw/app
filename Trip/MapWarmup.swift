import MapKit
import UIKit

/// Draws an off-screen picture of the map around each place at launch, so its tiles are already
/// downloaded when the map moves there. MapKit has no prefetch API; this relies on the snapshotter
/// sharing the system's tile cache, which Apple does not promise.
enum MapWarmup {
    /// Whether this launch has warmed up already: the map runs it each time it shows again.
    @MainActor private static var done = false

    /// Only the places on a day: one full-size 3D picture each is hard work for the phone, and saved places run to many dozens.
    @MainActor static func run(_ places: [Place], distance: CLLocationDistance) {
        guard !done else { return }
        done = true
        let places = places.filter { $0.day != nil }
        Task {
            let configuration = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)
            configuration.pointOfInterestFilter = .excludingAll
            let size = await MainActor.run {
                UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.size }.first
            }
            guard let size else { return }
            var seen = Set<String>()
            for place in places where seen.insert("\(place.lat),\(place.lng)").inserted {
                let options = MKMapSnapshotter.Options()
                options.preferredConfiguration = configuration
                options.camera = MKMapCamera(lookingAtCenter: place.coordinate, fromDistance: distance, pitch: 0, heading: 0)
                options.size = size
                _ = try? await MKMapSnapshotter(options: options).start()
            }
        }
    }
}
