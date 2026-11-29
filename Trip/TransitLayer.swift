import MapKit
import SwiftUI

/// The stations and their numbered exits around the map's view, from trip.zyx.tw.
@MainActor
@Observable
final class TransitLayer {
    /// Closer than this, stations show; exits need a closer look still.
    static let stationDistance: CLLocationDistance = 6000
    static let exitDistance: CLLocationDistance = 2000

    private(set) var stations: [Stations.Station] = []
    private(set) var exits: [Stations.Exit] = []
    private(set) var showExits = false

    private var loaded: MKCoordinateRegion?
    private var task: Task<Void, Never>?

    /// Called when the camera stops: loads the view and a margin around it, unless that is loaded already.
    func update(region: MKCoordinateRegion, distance: CLLocationDistance) {
        showExits = distance < Self.exitDistance
        guard distance < Self.stationDistance else { return }
        if let loaded, loaded.contains(region) { return }
        let wider = MKCoordinateRegion(
            center: region.center,
            span: .init(latitudeDelta: region.span.latitudeDelta * 2, longitudeDelta: region.span.longitudeDelta * 2)
        )
        task?.cancel()
        task = Task {
            let c = wider.center
            let s = wider.span
            guard let found = try? await TripAPI.stations(
                south: c.latitude - s.latitudeDelta / 2, west: c.longitude - s.longitudeDelta / 2,
                north: c.latitude + s.latitudeDelta / 2, east: c.longitude + s.longitudeDelta / 2
            ), !Task.isCancelled else { return }
            stations = found.stations
            exits = found.exits
            loaded = wider
        }
    }
}

extension MKCoordinateRegion {
    func contains(_ other: MKCoordinateRegion) -> Bool {
        abs(other.center.latitude - center.latitude) + other.span.latitudeDelta / 2 <= span.latitudeDelta / 2
            && abs(other.center.longitude - center.longitude) + other.span.longitudeDelta / 2 <= span.longitudeDelta / 2
    }
}

/// A station: its emoji with the same white outline as the places' pins, smaller.
struct StationMark: View {
    let kind: String

    var body: some View {
        EmojiPin(emoji: kind == "subway" ? "🚇" : "🚉", grow: 0, base: 20)
    }
}

/// An exit, drawn like the yellow exit signs in Japanese stations.
struct ExitMark: View {
    let label: String

    var body: some View {
        Text(label.isEmpty ? " " : label)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, label.isEmpty ? Space.hairline : Space.tight)
            .padding(.vertical, Space.hairline)
            .background(Color(red: 1, green: 0.82, blue: 0), in: .capsule)
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
    }
}
