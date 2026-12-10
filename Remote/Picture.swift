import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A picture from the conversation, fetched once and kept while the app runs.
struct Picture: View {
    let row: String
    let session: String
    /// A picture on the web, fetched from there: its https address.
    var link: String?
    /// A bubble of its own: cut to this shape, as big as the photo in proportion (`PhotoBubble`).
    var bubble: UnevenRoundedRectangle?
    @Environment(\.remote) private var api
    let zoom: (UIImage) -> Void
    @State private var image: UIImage?
    @State private var missing = false

    @MainActor private static let kept = NSCache<NSString, UIImage>()

    /// A picture the phone already holds, such as one it is sending, shown under `row` with no request.
    @MainActor static func keep(_ image: UIImage, as row: String) {
        kept.setObject(image, forKey: row as NSString)
    }

    /// The picture kept under one row, kept under another too: the row a sent picture has in the conversation.
    @MainActor static func move(_ from: String, to row: String) {
        if let image = kept.object(forKey: from as NSString) { kept.setObject(image, forKey: row as NSString) }
    }

    var body: some View {
        Group {
            if let image, let bubble {
                let size = PhotoBubble.fit(image.size)
                Button { zoom(image) } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipShape(bubble)
                        .contentShape(bubble)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("放大圖片")
            } else if let image {
                Button { zoom(image) } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 280, maxHeight: 360)
                        .clipShape(.rect(cornerRadius: Corner.picture))
                        .contentShape(.rect(cornerRadius: Corner.picture))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("放大圖片")
            } else {
                Rectangle()
                    .fill(.fill.tertiary)
                    .frame(width: 160, height: 120)
                    .clipShape(bubble.map(AnyShape.init) ?? AnyShape(.rect(cornerRadius: Corner.picture)))
                    .overlay {
                        if missing {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        } else if !RemoteAPI.sample {
                            ProgressView()
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .task(id: row) {
            if let kept = Self.kept.object(forKey: row as NSString) {
                image = kept
                return
            }
            let data: Data?
            if let link { data = try? await Self.web(link) } else { data = try? await api.image(row, in: session) }
            guard let data, let loaded = UIImage(data: data) else {
                missing = true
                return
            }
            Self.kept.setObject(loaded, forKey: row as NSString)
            image = loaded
        }
    }

    /// A picture from the web: over https only, and no heavier than a picture kilod sends.
    private static func web(_ address: String) async throws -> Data {
        // The owner's own site only, as kilod's history already keeps it: a picture never calls anywhere else.
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", url.host?.lowercased() == "dev.zyx.tw"
        else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 12 * 1024 * 1024 else { throw URLError(.badServerResponse) }
        return data
    }
}

/// The picture the person tapped, for the full screen.
struct Zoomed: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// A picture on the whole screen: pinch or double tap to zoom, drag to move, tap to close.
struct ZoomedPicture: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var settled: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var rested: CGSize = .zero

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .contentShape(.rect)
            .gesture(MagnifyGesture()
                .onChanged { scale = min(max(settled * $0.magnification, 1), 6) }
                .onEnded { _ in
                    settled = scale
                    if scale == 1 { withAnimation(.snappy) { offset = .zero; rested = .zero } }
                })
            .simultaneousGesture(DragGesture()
                .onChanged { drag in
                    guard scale > 1 else { return }
                    offset = CGSize(width: rested.width + drag.translation.width, height: rested.height + drag.translation.height)
                }
                .onEnded { drag in
                    // At rest size, a pull down closes it, as in Photos.
                    if scale == 1, drag.translation.height > 80 { dismiss() }
                    rested = offset
                })
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    scale = scale > 1 ? 1 : 2.5
                    settled = scale
                    offset = .zero
                    rested = .zero
                }
            }
            .onTapGesture { dismiss() }
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                RoundButton(systemImage: "xmark", label: "關閉") { dismiss() }
                    .padding()
            }
    }
}
