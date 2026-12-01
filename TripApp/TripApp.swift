import SwiftUI

/// The trip app for the people on a trip: sign in, then straight to the trip's map.
@main
struct TripApp: App {
    var body: some Scene {
        WindowGroup {
            TripRoot()
        }
    }
}

private struct TripRoot: View {
    @State private var signedIn = Account.token != nil
    @State private var path = NavigationPath()

    var body: some View {
        if signedIn {
            NavigationStack(path: $path) {
                TripScreen(path: $path)
            }
        } else {
            // Its own scheme: iOS keeps an old list of the apps trip.zyx.tw names for days, so an
            // https callback for a new app is refused until it updates.
            SignIn(title: "Trip", callback: .customScheme("tw.zyx.trip")) { signedIn = true }
        }
    }
}
