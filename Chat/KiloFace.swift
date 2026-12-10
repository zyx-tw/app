import SwiftUI
#if canImport(ZyxKit)
import ZyxKit
#endif

/// Kilo's face, the same on the iPhone and the Mac. A cut-out character (`cutout`, or a still whose corner is clear,
/// for a manifest from a kilod that predates the flag) is drawn as it is, with no
/// background, plate or mask of the app's own; a pixel one (`pixel`) keeps its hard edges. A photo sits in a circle
/// of its `background`. With no avatar it is the zyx mark in a black circle.
public struct KiloFace: View {
    let set: AvatarSet
    let state: String
    let manifest: AvatarManifest?
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var scale

    /// `size` is how tall the character is drawn: a cut-out one is cut to the box that holds it in every state and
    /// frame (`AvatarSet`), so it fills that height; pixel art takes the nearest height where each of its pixels
    /// covers whole screen pixels.
    public init(set: AvatarSet, state: String, manifest: AvatarManifest?, size: CGFloat) {
        self.set = set
        self.state = state
        self.manifest = manifest
        self.size = size
    }

    public var body: some View {
        Group {
            if let manifest, let picture = set.stills[manifest.still(state)] {
                if set.block != nil || (manifest.cutout ?? AvatarManifest.clearCorner(picture)) {
                    character(picture, manifest)
                } else {
                    ZStack {
                        Circle().fill(Self.color(manifest.background))
                        Image(decorative: picture, scale: 1).resizable().scaledToFill()
                    }
                    .frame(width: size, height: size)
                    .clipShape(.circle)
                }
            } else {
                ZStack {
                    Circle().fill(.black)
                    ZyxMark().fill(.white).padding(size * 0.24)
                }
                .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }

    /// The character as it is, no plate: its state's loop playing in a layer, or its still. The loop stops with
    /// Reduce Motion and while the app is not in front.
    private func character(_ picture: CGImage, _ manifest: AvatarManifest) -> some View {
        let loop = set.loops[state]
        let images = loop?.images ?? [picture]
        let first = images.first ?? picture
        let height = AvatarArt.crisp(size, block: set.block, scale: scale)
        let width = height * CGFloat(first.width) / CGFloat(max(1, first.height))
        return SpriteFrames(images: images, delays: loop?.delays ?? [1], pixel: set.block != nil || manifest.pixel == true,
                            moving: !still && phase == .active)
            .frame(width: width, height: height)
    }

    static func color(_ hex: String) -> Color {
        guard let value = UInt32(hex.dropFirst(), radix: 16) else { return .black }
        return Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}
