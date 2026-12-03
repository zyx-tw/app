import LinkPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The share sheet's "trip": one tap sends the post to the inbox on trip.zyx.tw, which saves its places.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let host = UIHostingController(rootView: ShareView(items: items) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

/// The post's picture in the middle, then sending, sent or why not. It closes by itself once sent.
/// iOS 26 draws a share extension's sheet opaque whatever its background, so the content sits centered.
struct ShareView: View {
    let items: [NSExtensionItem]
    let onClose: () -> Void

    private enum Phase: Equatable { case sending, sent, failed(String) }
    @State private var phase = Phase.sending
    @State private var picture: UIImage?

    var body: some View {
        VStack(spacing: Space.section) {
            ZStack {
                RoundedRectangle(cornerRadius: Corner.card).fill(Color(.tertiarySystemFill))
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                        .transition(.opacity)
                } else {
                    Text("🗺️").font(.system(size: 64))
                }
            }
            .frame(width: 240, height: 240)
            .clipShape(.rect(cornerRadius: Corner.card))
            Group {
                switch phase {
                case .sending:
                    Label("加入中", systemImage: "arrow.up.circle")
                        .foregroundStyle(.secondary)
                case .sent:
                    Label("已加入收藏", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .failed(let message):
                    Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .font(.title3.weight(.semibold))
            if case .failed = phase {
                Button("關閉", action: onClose).buttonStyle(.glass).controlSize(.large)
            }
        }
        .padding(Space.wide)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .onTapGesture { if phase != .sending { onClose() } }
        .task { await send() }
    }

    private func send() async {
        let (url, text) = await Self.read(items)
        if let link = URL(string: url) {
            Task {
                let found = await Self.picture(of: link)
                withAnimation(.smooth(duration: 0.25)) { picture = found }
            }
        }
        guard !url.isEmpty || !text.isEmpty else {
            phase = .failed("沒有可以加入的內容")
            return
        }
        guard let token = Account.token else {
            phase = .failed("先打開 trip app 登入")
            return
        }
        var request = URLRequest(url: Account.base.appending(path: "api/saved/shares"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["url": url, "text": text])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 202 {
                withAnimation(.smooth(duration: 0.2)) { phase = .sent }
                try? await Task.sleep(for: .milliseconds(1200))
                onClose()
            } else {
                let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
                phase = .failed(status == 401 ? "登入過期，先打開 trip app 登入" : message ?? "加入失敗（\(status)）")
            }
        } catch {
            phase = .failed("連不上 trip.zyx.tw")
        }
    }

    /// The post's picture: trip.zyx.tw reads Instagram and Threads, which hide it from the phone; other pages give their preview.
    static func picture(of url: URL) async -> UIImage? {
        if let token = Account.token,
           var query = URLComponents(url: Account.base.appending(path: "api/post"), resolvingAgainstBaseURL: false) {
            query.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
            var request = URLRequest(url: query.url!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            struct Post: Decodable { let images: [String] }
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let first = (try? JSONDecoder().decode(Post.self, from: data))?.images.first.flatMap(URL.init(string:)),
               let (bytes, _) = try? await URLSession.shared.data(from: first),
               let image = UIImage(data: bytes) {
                return image
            }
        }
        return await preview(of: url)
    }

    private static func preview(of url: URL) async -> UIImage? {
        let provider = LPMetadataProvider()
        provider.timeout = 4
        guard let found = try? await provider.startFetchingMetadata(for: url),
              let image = found.imageProvider ?? found.iconProvider else { return nil }
        return await withCheckedContinuation { done in
            image.loadObject(ofClass: UIImage.self) { object, _ in done.resume(returning: object as? UIImage) }
        }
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
