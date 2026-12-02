import CryptoKit
import SwiftUI
import UIKit

/// Downloads place photos through trip.zyx.tw at 800 px, keeps them in memory and on disk, so a card opens on a
/// finished picture and a later launch downloads nothing again. A card's own photo goes first; the rest of the
/// trip's photos come behind it, a few at a time, so they never hold up the one on screen.
@MainActor
final class Photos {
    static let shared = Photos()

    private let cache = NSCache<NSURL, UIImage>()
    private var loading: [URL: Task<UIImage?, Never>] = [:]
    /// Photos waiting to be fetched ahead of need, first in line first.
    private var queue: [URL] = []
    private var running = 0
    /// How many photos download ahead of need at once.
    private static let ahead = 4
    private static let folder: URL = {
        let folder = URL.cachesDirectory.appending(path: "photos", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        if let task = loading[url] { return await task.value }
        let file = Self.file(for: url)
        let task = Task<UIImage?, Never> {
            // Decode off the main thread, so the first frame of a swipe does not stall.
            if let image = await Task.detached(operation: { () -> UIImage? in
                (try? Data(contentsOf: file)).flatMap(UIImage.init(data:))?.preparingForDisplay()
            }).value { return image }
            guard let (data, response) = try? await URLSession.shared.data(for: TripAPI.photoRequest(url)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return await Task.detached {
                guard let image = UIImage(data: data)?.preparingForDisplay() else { return nil }
                try? data.write(to: file, options: .atomic)
                return image
            }.value
        }
        loading[url] = task
        let image = await task.value
        loading[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    /// Queues every photo, in the order given, to download a few at a time while the person looks at the map.
    func prefetch(_ urls: [URL]) {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "previewOnly") { return }
        #endif
        let waiting = Set(queue)
        queue += urls.filter { cached($0) == nil && !waiting.contains($0) }
        pump()
    }

    /// Downloads queued photos to disk only: decoding hundreds of pictures nobody looks at yet would cost memory and heat.
    private func pump() {
        while running < Self.ahead, !queue.isEmpty {
            let url = queue.removeFirst()
            let file = Self.file(for: url)
            if cached(url) != nil || loading[url] != nil || FileManager.default.fileExists(atPath: file.path) { continue }
            running += 1
            Task {
                if let (data, response) = try? await URLSession.shared.data(for: TripAPI.photoRequest(url)),
                   (response as? HTTPURLResponse)?.statusCode == 200 {
                    await Task.detached { try? data.write(to: file, options: .atomic) }.value
                }
                running -= 1
                pump()
            }
        }
    }

    /// The file a photo is kept in: its address, hashed to a name.
    private static func file(for url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name)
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
