import CoreLocation
import SwiftUI

/// Every trip; every saved place is a button at the top right, the services list one at the top left. On launch it opens the trip the person stands in,
/// else the one under way or coming next; the map's back button returns here.
struct TripScreen: View {
    /// Back to the list of services.
    var onExit: () -> Void = {}

    @State private var trips: [TripsFound.Summary]?
    @State private var failed = false
    @State private var path = NavigationPath()
    @State private var opened = false
    @State private var location = CLLocationManager()

    /// A page over the list: a trip's map, or every saved place.
    enum Page: Hashable {
        case trip(String)
        case saved
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("旅行")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onExit) { Image(systemName: "chevron.left") }
                            .accessibilityLabel("所有服務")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink(value: Page.saved) { Image(systemName: "star") }
                            .accessibilityLabel("全部收藏")
                    }
                }
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .trip(let id): TripPage(id: id, path: $path)
                    case .saved:
                        PlaceList(places: [], near: Here.now(location), allSaved: true, reload: {}) { _ in }
                    }
                }
        }
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let trips {
            List(trips) { trip in
                NavigationLink(value: Page.trip(trip.id)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trip.title)
                        Text(Self.subtitle(of: trip))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .refreshable { await load() }
        } else if failed {
            ContentUnavailableView {
                Label("連不上 trip.zyx.tw", systemImage: "wifi.exclamationmark")
            } actions: {
                Button("再試一次") { Task { await load() } }
            }
        } else {
            ProgressView()
        }
    }

    private func load() async {
        failed = false
        location.requestWhenInUseAuthorization()
        do {
            let found = try await TripAPI.trips()
            trips = found
            // Only the first load opens a trip; coming back to the list stays here.
            guard !opened else { return }
            opened = true
            if let start = TripAPI.start(found, at: Here.now(location)) {
                path.append(Page.trip(start.id))
            }
        } catch {
            failed = trips == nil
        }
    }

    private static func subtitle(of trip: TripsFound.Summary) -> String {
        guard !trip.startDate.isEmpty else { return trip.area ?? "" }
        return "\(day(trip.startDate)) 至 \(day(trip.endDate))"
    }

    private static func day(_ iso: String) -> String {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? "\(parts[1])月\(parts[2])日" : iso
    }
}

/// One trip's map, loaded by id.
private struct TripPage: View {
    let id: String
    @Binding var path: NavigationPath
    @State private var trip: Trip?
    @State private var failed = false

    var body: some View {
        Group {
            if let trip {
                MapScreen(trip: trip, path: $path) { await load() }
            } else if failed {
                ContentUnavailableView {
                    Label("連不上 trip.zyx.tw", systemImage: "wifi.exclamationmark")
                } actions: {
                    Button("再試一次") { Task { await load() } }
                }
            } else {
                ProgressView()
            }
        }
        .task { await load() }
    }

    private func load() async {
        failed = false
        do {
            trip = try await TripAPI.trip(id)
        } catch {
            // A failed refresh keeps the trip on screen.
            failed = trip == nil
        }
    }
}
