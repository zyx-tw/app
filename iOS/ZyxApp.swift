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

    /// The services this person may use. Every person has trip for now; auth.zyx.tw will list them.
    private let allowed: [Service] = [.trip]

    var body: some View {
        Group {
            if let current {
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
        case .trip: MapScreen(trip: .sample)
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
