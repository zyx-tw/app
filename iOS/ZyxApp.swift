import AuthenticationServices
import SwiftUI

@main
struct ZyxApp: App {
    var body: some Scene {
        WindowGroup {
            Root()
        }
    }
}

/// A service with its own website and API on zyx.tw, shown here as one screen.
enum Service: String, CaseIterable, Identifiable {
    case trip

    var id: String { rawValue }
    var title: String {
        switch self {
        case .trip: "旅行"
        }
    }
    var emoji: String {
        switch self {
        case .trip: "🗺️"
        }
    }
}

/// Opens the one service a person may use, or the last one they used; else lets them pick.
struct Root: View {
    @AppStorage("lastService") private var last = ""
    @State private var current: Service?
    @State private var signedIn = Account.token != nil || Self.readOnly

    /// `-readOnly YES` in a debug build skips sign-in and reads with the build's read-only token, for the simulator.
    #if DEBUG
    private static let readOnly = UserDefaults.standard.bool(forKey: "readOnly")
    #else
    private static let readOnly = false
    #endif

    /// The services this person may use. Every person has trip for now; auth.zyx.tw will list them.
    private let allowed: [Service] = [.trip]

    var body: some View {
        Group {
            if !signedIn {
                SignIn { signedIn = true }
            } else if let current {
                screen(of: current)
            } else {
                ServicePicker(services: allowed) { pick($0) }
            }
        }
        .onAppear {
            guard current == nil else { return }
            let id = Launch.service(allowed: allowed.map(\.rawValue), last: last.isEmpty ? nil : last)
            current = id.flatMap(Service.init(rawValue:))
        }
    }

    private func pick(_ service: Service) {
        last = service.rawValue
        current = service
    }

    @ViewBuilder
    private func screen(of service: Service) -> some View {
        switch service {
        case .trip: TripScreen { current = nil }
        }
    }
}

/// A title and one button: the sheet signs in through auth.zyx.tw and hands the app its token.
private struct SignIn: View {
    let onDone: () -> Void
    @Environment(\.webAuthenticationSession) private var session
    @State private var failure: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 24) {
            Text("zyx").font(.largeTitle.bold())
            Button {
                Task { await signIn() }
            } label: {
                Text("登入").frame(minWidth: 120)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(busy)
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func signIn() async {
        busy = true
        defer { busy = false }
        let (verifier, challenge) = Account.pkce()
        do {
            let callback = try await session.authenticate(using: Account.linkURL(challenge: challenge), callback: .https(host: "trip.zyx.tw", path: "/app/done"), additionalHeaderFields: [:])
            try await Account.finish(callback: callback, verifier: verifier)
            onDone()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            failure = nil
        } catch let error as Account.Failure {
            failure = error.message
        } catch {
            failure = "登入失敗，請再試一次"
        }
    }
}

/// Every service the person may use, to pick one.
private struct ServicePicker: View {
    let services: [Service]
    let onPick: (Service) -> Void

    var body: some View {
        NavigationStack {
            List(services) { service in
                Button {
                    onPick(service)
                } label: {
                    Label {
                        Text(service.title)
                    } icon: {
                        Text(service.emoji)
                    }
                }
            }
            .navigationTitle("zyx")
        }
    }
}
