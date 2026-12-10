import SwiftUI
#if canImport(ZyxKit)
import ZyxKit
#endif

/// Kilo's face, the same on the iPhone and the Mac. A cut-out character (`cutout`, or a still whose corner is clear,
/// for a manifest from a kilod that predates the flag) is drawn as it is, with no
/// background, plate or mask of the app's own; a pixel one (`pixel`) keeps its hard edges. A photo sits in a circle
/// of its `background`. With no avatar it is the zyx mark in a black circle.
public struct KiloFace: View {
    let still: CGImage?
    let manifest: AvatarManifest?
    let size: CGFloat

    public init(still: CGImage?, manifest: AvatarManifest?, size: CGFloat) {
        self.still = still
        self.manifest = manifest
        self.size = size
    }

    private var image: Image? { still.map { Image(decorative: $0, scale: 1) } }

    public var body: some View {
        Group {
            if let image, let manifest, let still, manifest.cutout ?? AvatarManifest.clearCorner(still) {
                image.resizable().interpolation(manifest.pixel == true ? .none : .high).scaledToFit()
            } else if let image, let manifest {
                ZStack {
                    Circle().fill(Self.color(manifest.background))
                    image.resizable().scaledToFill()
                }
                .clipShape(.circle)
            } else {
                ZStack {
                    Circle().fill(.black)
                    ZyxMark().fill(.white).padding(size * 0.24)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func color(_ hex: String) -> Color {
        guard let value = UInt32(hex.dropFirst(), radix: 16) else { return .black }
        return Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}
