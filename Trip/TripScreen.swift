import SwiftUI

/// Loads the current trip from trip.zyx.tw, then shows its map.
struct TripScreen: View {
    @State private var trip: Trip?
    @State private var failed = false

    var body: some View {
        Group {
            if let trip {
                MapScreen(trip: trip) { await load() }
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
            trip = try await TripAPI.currentTrip()
        } catch {
            // A failed refresh keeps the trip on screen.
            failed = trip == nil
        }
    }
}
