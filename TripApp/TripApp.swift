import SwiftUI

/// trip: one trip's map for the people on it. Sign in, then the map; no list of trips.
@main
struct TripApp: App {
    var body: some Scene {
        WindowGroup {
            TripRoot()
        }
    }
}

private struct TripRoot: View {
    /// The trip this app is for.
    private static let trip = "2027-tokyo"
    @State private var signedIn = Account.token != nil
    @State private var path = NavigationPath()

    var body: some View {
        Group {
            if signedIn {
                NavigationStack(path: $path) {
                    TripPage(id: Self.trip, path: $path)
                }
            } else {
                SignIn(title: "trip") { signedIn = true }
            }
        }
        // A sign-in trip.zyx.tw no longer takes goes back to signing in, not to "cannot connect".
        .onReceive(NotificationCenter.default.publisher(for: Account.signedOut)) { _ in
            path = NavigationPath()
            signedIn = false
        }
    }
}
