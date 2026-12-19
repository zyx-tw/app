import CoreLocation
import CryptoKit
import UIKit
import os

/// The places the person stays at, from the system's visit monitoring (not continuous GPS), handed to kilod for Kilo
/// to tell a day as a timeline, and the way between them from significant location changes (a point every 500 m or
/// more, at most every 5 minutes, from cell and Wi-Fi), so the Life page draws the streets taken, not a straight line. The app asks for location only once Kilo has used it (`GET /visits` says `wanted`),
/// and only in front. The system asks in 2 steps: "While Using" first, then, at a later visit while the app is not
/// in front, whether to change to Always. Only Always lets a visit launch the app again after the system ended it.
///
/// The manager is made at every launch, the background ones too: the system delivers what it held once a manager
/// with a delegate exists. Each visit is queued on the phone first, then sent; what kilod has not taken waits for
/// the next visit or the next coming to the front. The system tells a visit at arrival and again at departure:
/// both get the same id, from the arrival, so the later one replaces the first on kilo. Points wait in a queue of
/// their own and go to `POST /visits/points`. Nothing here logs a place.
@MainActor
final class Location: NSObject, CLLocationManagerDelegate {
    static let shared = Location()

    private nonisolated static let log = Logger(subsystem: "tw.zyx.app", category: "location")
    private static let queueKey = "location.queue"
    private static let pointsKey = "location.points"
    private var manager: CLLocationManager?
    private var sending = false

    private static var available: Bool { !RemoteAPI.sample && RemoteAPI.pusher != nil }

    /// At every launch, in front or woken by a visit.
    func launch() {
        guard Self.available else { return }
        let manager = CLLocationManager()
        manager.delegate = self
        self.manager = manager
        start()
    }

    /// The app came to the front: ask once Kilo wants visits, and send what waits.
    func foreground() async {
        guard Self.available, let manager, let api = RemoteAPI.pusher else { return }
        if manager.authorizationStatus == .notDetermined {
            guard (try? await api.visitState().wanted) == true else { return }
            manager.requestAlwaysAuthorization()
        }
        await send()
    }

    private func start() {
        guard let manager else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            manager.startMonitoringVisits()
            // Relaunches the app at a new point once it is Always, as visits do.
            manager.startMonitoringSignificantLocationChanges()
        default: break
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in Location.shared.start() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        let arrival = visit.arrivalDate == .distantPast ? nil : visit.arrivalDate.timeIntervalSince1970
        let departure = visit.departureDate == .distantFuture ? nil : visit.departureDate.timeIntervalSince1970
        let lat = visit.coordinate.latitude, lon = visit.coordinate.longitude
        let seen = Visit(id: Self.id(arrival: arrival, departure: departure, lat: lat, lon: lon), arrival: arrival,
                         departure: departure, lat: lat, lon: lon, accuracy: visit.horizontalAccuracy)
        Task { @MainActor in
            Location.shared.queue(seen)
            await Location.shared.woke()
        }
    }

    /// A significant location change. The first one after starting may be an older position the system held: its
    /// own timestamp says when the phone was there.
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let seen = locations.filter { $0.horizontalAccuracy >= 0 }.map {
            LocationPoint(at: $0.timestamp.timeIntervalSince1970, lat: $0.coordinate.latitude, lon: $0.coordinate.longitude,
                          accuracy: $0.horizontalAccuracy)
        }
        guard !seen.isEmpty else { return }
        Task { @MainActor in
            Location.shared.queue(points: seen)
            await Location.shared.woke()
        }
    }

    /// A visit or a point is a wake CoreMotion does not give: what waits goes, and the motion since the last read too.
    private func woke() async {
        await send()
        await Motion.shared.sync(front: false)
        await ShareSender.shared.flush()
        await ScreenTime.shared.sync(front: false)
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Self.log.error("location: \(error.localizedDescription)")
    }

    /// One id for the arrival and the departure of the same visit: made from the arrival, or from the departure
    /// when the system did not know the arrival, and the place rounded to about 100 m.
    nonisolated static func id(arrival: Double?, departure: Double?, lat: Double, lon: Double) -> String {
        let key = arrival.map { "a\(Int($0))" } ?? "d\(Int(departure ?? 0))"
        let text = "\(key)|\((lat * 1000).rounded())|\((lon * 1000).rounded())"
        var bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])).uuidString
    }

    private var waiting: [Visit] {
        get {
            UserDefaults.standard.data(forKey: Self.queueKey).flatMap { try? JSONDecoder().decode([Visit].self, from: $0) } ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.queueKey) }
    }

    /// The newest word on a visit replaces an older one still waiting; the queue keeps the last 1000.
    private func queue(_ visit: Visit) {
        // One kilod would refuse would hold back every page after it.
        guard visit.valid else { return }
        var all = waiting.filter { $0.id != visit.id }
        all.append(visit)
        waiting = Array(all.suffix(1000))
    }

    private var waitingPoints: [LocationPoint] {
        get {
            UserDefaults.standard.data(forKey: Self.pointsKey).flatMap { try? JSONDecoder().decode([LocationPoint].self, from: $0) } ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.pointsKey) }
    }

    /// The queue keeps the last 2000 points, about a week of moving.
    private func queue(points: [LocationPoint]) {
        let valid = points.filter(\.valid)
        guard !valid.isEmpty else { return }
        waitingPoints = Array((waitingPoints + valid).suffix(2000))
    }

    /// Sends what waits, a page at a time, inside a background task: a wake by a visit gives little time.
    func send() async {
        guard Self.available, let api = RemoteAPI.pusher, !sending, !waiting.isEmpty || !waitingPoints.isEmpty else { return }
        sending = true
        let task = UIApplication.shared.beginBackgroundTask(withName: "visits")
        defer {
            sending = false
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
        while !waiting.isEmpty {
            let page = Array(waiting.prefix(VisitUpload.most))
            do {
                try await api.visits(VisitUpload(visits: page))
            } catch {
                Self.log.error("location: \(page.count) visits not sent: \(error.localizedDescription)")
                return
            }
            let sent = Set(page.map(\.id))
            // A visit told again while this page was on its way stays.
            waiting = waiting.filter { visit in !sent.contains(visit.id) || !page.contains(visit) }
        }
        while !waitingPoints.isEmpty {
            let page = Array(waitingPoints.prefix(PointUpload.most))
            do {
                try await api.points(PointUpload(points: page))
            } catch {
                Self.log.error("location: \(page.count) points not sent: \(error.localizedDescription)")
                return
            }
            // Points that came while this page was on its way stay.
            let sent = Set(page.map(\.at))
            waitingPoints = waitingPoints.filter { !sent.contains($0.at) }
        }
    }
}
