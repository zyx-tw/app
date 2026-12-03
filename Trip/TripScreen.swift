import CoreLocation
import SwiftUI

/// Every trip, with every saved place at the top right; the back button returns to the services list.
/// On launch it opens the trip the person stands in, else the one under way or coming next.
struct TripScreen: View {
    /// The app's one navigation stack, shared with the services list.
    @Binding var path: NavigationPath

    @State private var trips: [TripsFound.Summary]?
    @State private var failed = false
    /// A trip opens by itself once per app launch, not each time the list is opened again.
    @MainActor private static var opened = false
    @State private var location = CLLocationManager()

    /// A page over the list: a trip's map, or every saved place.
    enum Page: Hashable {
        case trip(String)
        case saved
    }

    var body: some View {
        content
                .navigationTitle("旅行")
                .toolbar {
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
                .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let trips {
            List(trips) { trip in
                NavigationLink(value: Page.trip(trip.id)) {
                    VStack(alignment: .leading, spacing: Space.hairline) {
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
            guard !Self.opened else { return }
            Self.opened = true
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
struct TripPage: View {
    let id: String
    @Binding var path: NavigationPath
    @State private var trip: Trip?
    @State private var failed = false
    /// trip.zyx.tw answers 404: the person signed in is not on this trip.
    @State private var notMember = false
    @State private var showAbout = false

    var body: some View {
        Group {
            if let trip {
                MapScreen(trip: trip, path: $path) { await load() }
            } else if notMember {
                ContentUnavailableView {
                    Label("還沒加入這趟旅行", systemImage: "person.badge.clock")
                } description: {
                    Text("請旅伴把你加進來。分享到 trip 的貼文仍會存進你的收藏。")
                } actions: {
                    Button("再試一次") { Task { await load() } }
                        .buttonStyle(.glass)
                        .tint(.primary)
                }
                // The same about sheet as on the map: sign out or delete the account before joining a trip.
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showAbout = true } label: { Image(systemName: "info") }
                            .accessibilityLabel("關於 trip")
                    }
                }
                .sheet(isPresented: $showAbout) { About(name: nil) }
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
            notMember = false
        } catch let error as TripAPI.Failure where error.status == 404 && trip == nil {
            notMember = true
        } catch {
            // A failed refresh keeps the trip on screen.
            failed = trip == nil
        }
    }
}
