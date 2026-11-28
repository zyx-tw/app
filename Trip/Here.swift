import CoreLocation

/// Where the person is. Debug builds stand at Tokyo Station, so the trip can be tried from Taiwan.
enum Here {
    #if DEBUG
    static let fake: CLLocationCoordinate2D? = CLLocationCoordinate2D(latitude: 35.681236, longitude: 139.767125)
    #else
    static let fake: CLLocationCoordinate2D? = nil
    #endif

    static func now(_ manager: CLLocationManager) -> CLLocationCoordinate2D? {
        fake ?? manager.location?.coordinate
    }
}
