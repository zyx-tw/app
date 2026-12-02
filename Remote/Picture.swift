import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A picture from the conversation, fetched once and kept while the app runs.
struct Picture: View {
    let row: String
    let session: String
    @Environment(\.remote) private var api
    let zoom: (UIImage) -> Void
    @State private var image: UIImage?
    @State private var missing = false

    @MainActor private static let kept = NSCache<NSString, UIImage>()

    var body: some View {
        Group {
            if let image {
                Button { zoom(image) } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 280, maxHeight: 360)
                        .clipShape(.rect(cornerRadius: Corner.picture))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("放大圖片")
            } else {
                RoundedRectangle(cornerRadius: Corner.picture)
                    .fill(.fill.tertiary)
                    .frame(width: 160, height: 120)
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
            guard let data = try? await api.image(row, in: session), let loaded = UIImage(data: data) else {
                missing = true
                return
            }
            Self.kept.setObject(loaded, forKey: row as NSString)
            image = loaded
        }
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
