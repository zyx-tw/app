import AuthenticationServices
import SwiftUI

@main
struct ZyxApp: App {
    init() {
        // Here and not in a view: when the Mac's push starts a Live Activity, iOS wakes the app
        // in the background without a window, and the new activity's token must still reach the Mac.
        Task { await LiveActivity.follow() }
    }

    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Root()
        }
        .onChange(of: phase) { _, now in
            if now == .active { Task { await LiveActivity.resend() } }
        }
    }
}

/// A service with its own website and API on zyx.tw, shown here as one screen.
enum Service: String, CaseIterable, Identifiable {
    case trip
    case remote

    var id: String { rawValue }
    var title: String {
        switch self {
        case .trip: "旅行"
        case .remote: "遠端"
        }
    }
    var emoji: String {
        switch self {
        case .trip: "🗺️"
        case .remote: "💻"
        }
    }
}

/// The services list, with the one a person may use, or the last one they used, opened over it.
/// One navigation stack holds both, so the system back button and the edge swipe return to the list.
struct Root: View {
    @AppStorage("lastService") private var last = ""
    @State private var path = NavigationPath()
    @State private var opened = false
    /// The conversation a tap on the Live Activity asked for, until the remote opens it.
    @State private var asked: RemoteAsk?
    @State private var signedIn = Account.token != nil || Self.readOnly

    /// `-readOnly YES` in a debug build skips sign-in and reads with the build's read-only token, for the simulator.
    #if DEBUG
    private static let readOnly = UserDefaults.standard.bool(forKey: "readOnly")
    #else
    private static let readOnly = false
    #endif

    /// The services this person may use. Every person has trip for now; auth.zyx.tw will list them.
    /// The remote shows only in a build that knows the Mac, and the Mac itself decides who may ask.
    private let allowed: [Service] = RemoteAPI.configured ? [.trip, .remote] : [.trip]

    var body: some View {
        if !signedIn {
            SignIn { signedIn = true }
        } else {
            NavigationStack(path: $path) {
                ServicePicker(services: allowed) { pick($0) }
                    .navigationDestination(for: Service.self) { service in
                        switch service {
                        case .trip: TripScreen(path: $path)
                        case .remote: RemoteScreen(path: $path, asked: $asked)
                        }
                    }
            }
            .onAppear {
                // Only the first time: coming back to the list stays on it.
                guard !opened else { return }
                opened = true
                let id = Launch.service(allowed: allowed.map(\.rawValue), last: last.isEmpty ? nil : last)
                guard let service = id.flatMap(Service.init(rawValue:)) else { return }
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { path.append(service) }
            }
            .onOpenURL { url in
                // A tap on the Live Activity: straight to that conversation, over the remote's list.
                guard allowed.contains(.remote), let name = RemoteActivity.opening(url) else { return }
                opened = true
                last = Service.remote.rawValue
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { path = NavigationPath([Service.remote]) }
                asked = name.map(RemoteAsk.init)
            }
        }
    }

    private func pick(_ service: Service) {
        last = service.rawValue
        path.append(service)
    }
}

/// A title and one button: the sheet signs in through auth.zyx.tw and hands the app its token.
private struct SignIn: View {
    let onDone: () -> Void
    @Environment(\.webAuthenticationSession) private var session
    @State private var failure: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: Space.section) {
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
        // Centered on the screen, nothing else: the services are the whole page.
        HStack(spacing: Space.wide) {
            ForEach(services) { service in
                Button {
                    onPick(service)
                } label: {
                    VStack(spacing: Space.small) {
                        Text(service.emoji).font(.system(size: 56))
                        Text(service.title).font(.subheadline).foregroundStyle(.primary)
                    }
                    .frame(minWidth: 88, minHeight: 88)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar(.hidden, for: .navigationBar)
    }
}
