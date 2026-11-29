import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The share sheet's "zyx": a shared post goes to a trip's inbox on trip.zyx.tw.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let host = UIHostingController(rootView: ShareView(items: items) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

/// A trip as GET /api/trips lists it.
struct TripSummary: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let startDate: String
    let endDate: String
}

struct ShareView: View {
    let items: [NSExtensionItem]
    let onClose: () -> Void

    private enum Phase: Equatable { case loading, signedOut, ready, sending, sent, failed(String) }
    @State private var phase = Phase.loading
    @State private var trips: [TripSummary] = []
    @State private var trip: TripSummary?
    @State private var url = ""
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                if !url.isEmpty || !text.isEmpty {
                    Section {
                        Text(url.isEmpty ? text : url).lineLimit(3).font(.callout).foregroundStyle(.secondary)
                    }
                }
                switch phase {
                case .loading:
                    ProgressView()
                case .signedOut:
                    Text("先打開 zyx app 登入")
                case .ready, .sending, .sent, .failed:
                    if trips.count > 1 {
                        Picker("行程", selection: $trip) {
                            ForEach(trips) { Text($0.title).tag(Optional($0)) }
                        }
                    } else if let trip {
                        LabeledContent("行程", value: trip.title)
                    }
                    if case .failed(let message) = phase {
                        Text(message).foregroundStyle(.red)
                    }
                    if phase == .sent {
                        Label("已加入收件匣", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle("加入旅行")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onClose)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加入") { Task { await send() } }
                        .disabled(trip == nil || phase == .sending || phase == .sent || (url.isEmpty && text.isEmpty))
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        (url, text) = await Self.read(items)
        guard let token = Account.token else {
            phase = .signedOut
            return
        }
        do {
            var request = URLRequest(url: Account.base.appending(path: "api/trips"))
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 401 {
                phase = .signedOut
                return
            }
            trips = try JSONDecoder().decode([String: [TripSummary]].self, from: data)["trips"] ?? []
            trip = Self.current(trips)
            phase = trips.isEmpty ? .failed("還沒有可以加入的行程") : .ready
        } catch {
            phase = .failed("連不上 trip.zyx.tw")
        }
    }

    private func send() async {
        guard let trip, let token = Account.token else { return }
        phase = .sending
        var request = URLRequest(url: Account.base.appending(path: "api/trips/\(trip.id)/shares"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["url": url, "text": text])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 202 {
                phase = .sent
                try? await Task.sleep(for: .milliseconds(700))
                onClose()
            } else {
                let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
                phase = .failed(status == 401 ? "登入過期，先打開 zyx app 登入" : message ?? "加入失敗（\(status)）")
            }
        } catch {
            phase = .failed("連不上 trip.zyx.tw")
        }
    }

    /// The trip under way or coming next, else the newest.
    static func current(_ trips: [TripSummary]) -> TripSummary? {
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        return trips.filter { $0.endDate >= today }.min { $0.startDate < $1.startDate } ?? trips.first
    }

    /// The shared link and text. IG and Threads send a link, sometimes with text around it.
    static func read(_ items: [NSExtensionItem]) async -> (String, String) {
        var url = ""
        var text = ""
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if url.isEmpty, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let found = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, found.scheme == "https" {
                url = found.absoluteString
            } else if text.isEmpty, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let found = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                text = found
            }
        }
        // A link inside the text counts as the link.
        if url.isEmpty, let found = text.firstMatch(of: /https:\/\/\S+/) {
            url = String(found.output)
            text = text.replacingOccurrences(of: url, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text == url { text = "" }
        return (url, String(text.prefix(8000)))
    }
}
