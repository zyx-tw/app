import SwiftUI
import UIKit

/// Downloads place photos once, through trip.zyx.tw at 800 px, and keeps them in memory, so a card opens on a finished picture.
@MainActor
final class Photos {
    static let shared = Photos()

    private let cache = NSCache<NSURL, UIImage>()
    private var loading: [URL: Task<UIImage?, Never>] = [:]

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        if let task = loading[url] { return await task.value }
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await URLSession.shared.data(for: TripAPI.photoRequest(url)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            // Decode off the main thread, so the first frame of a swipe does not stall.
            return await Task.detached { UIImage(data: data)?.preparingForDisplay() }.value
        }
        loading[url] = task
        let image = await task.value
        loading[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    /// Starts every download now, nearest places first, while the person looks at the map.
    func prefetch(_ urls: [URL]) {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "previewOnly") { return }
        #endif
        for url in urls where cached(url) == nil {
            Task { _ = await load(url) }
        }
    }
}

/// A place photo: its tiny preview blurred at once, then the full picture fading in over it.
struct PhotoView: View {
    let url: URL?
    /// A 24 pixel wide preview, base64, from trip.zyx.tw; empty when there is none.
    let thumb: String

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 12, opaque: true)
            } else {
                Color.secondary.opacity(0.15)
            }
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url else { return }
            #if DEBUG
            // `-previewOnly 1` never loads the photo, to check how the preview looks.
            if UserDefaults.standard.bool(forKey: "previewOnly") { return }
            #endif
            if let ready = Photos.shared.cached(url) {
                image = ready
                return
            }
            let loaded = await Photos.shared.load(url)
            withAnimation(.easeOut(duration: 0.3)) { image = loaded }
        }
    }

    private var preview: UIImage? {
        Data(base64Encoded: thumb).flatMap(UIImage.init(data:))
    }
}
