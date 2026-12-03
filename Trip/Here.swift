import CoreLocation

/// Where the person is. The simulator stands at Tokyo Station, so the trip can be tried from Taiwan;
/// a phone, a debug build too, uses where it really is.
enum Here {
    #if targetEnvironment(simulator)
    static let fake: CLLocationCoordinate2D? = CLLocationCoordinate2D(latitude: 35.681236, longitude: 139.767125)
    #else
    static let fake: CLLocationCoordinate2D? = nil
    #endif

    static func now(_ manager: CLLocationManager) -> CLLocationCoordinate2D? {
        fake ?? manager.location?.coordinate
    }
}
