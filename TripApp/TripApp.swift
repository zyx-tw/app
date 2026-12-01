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
            SignIn(title: "Trip") { signedIn = true }
        }
    }
}
