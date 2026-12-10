#if canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

/// The frames of a loop (an animated PNG or WebP), each with how long it shows, in seconds.
public struct AvatarFrames: @unchecked Sendable {
    public let images: [CGImage]
    public let delays: [Double]

    public init(images: [CGImage], delays: [Double]) {
        self.images = images
        self.delays = delays
    }

    public var duration: Double { delays.reduce(0, +) }
}

/// An avatar's pictures, ready to draw: each still and each state's loop cut to one box, the box that holds the
/// character in every one of them, so the character fills the face and does not jump between states. Pixel art is
/// known by its blocks, not by the manifest: `block` is the size of one of its pixels as a part of the box's height.
public struct AvatarSet: @unchecked Sendable {
    public let stills: [String: CGImage]
    public let loops: [String: AvatarFrames]
    /// One of the art's pixels as a part of the box's height; nil when it is not pixel art.
    public let block: Double?

    public static let empty = AvatarSet(stills: [:], loops: [:], block: nil)

    init(stills: [String: CGImage], loops: [String: AvatarFrames], block: Double?) {
        self.stills = stills
        self.loops = loops
        self.block = block
    }

    /// The set from its files, by name: the manifest's stills and loops. A file that does not read is left out.
    /// A cut-out character is cut to its box; a photo is drawn whole.
    public init(manifest: AvatarManifest, files: [String: Data]) {
        var stills: [String: CGImage] = [:]
        for name in Set(manifest.states.values.map(\.still)) {
            if let data = files[name], let image = AvatarArt.frames(data)?.images.first { stills[name] = image }
        }
        var loops: [String: AvatarFrames] = [:]
        for (state, look) in manifest.states {
            if let name = look.loop, let data = files[name], let frames = AvatarArt.frames(data), !frames.images.isEmpty {
                loops[state] = frames
            }
        }
        let cutout = manifest.cutout ?? stills.values.first.map(AvatarManifest.clearCorner) ?? false
        guard cutout else {
            self.init(stills: stills, loops: loops, block: nil)
            return
        }
        // One box for all: the union of each picture's opaque part, as parts of its own size.
        let pictures = Array(stills.values) + loops.values.flatMap(\.images)
        let box = pictures.compactMap(AvatarArt.opaque).reduce(CGRect.null) { $0.union($1) }
        guard !box.isNull, box.width > 0, box.height > 0 else {
            self.init(stills: stills, loops: loops, block: nil)
            return
        }
        let block = stills.values.first.flatMap { image in
            AvatarArt.block(image).map { Double($0) / (Double(image.height) * box.height) }
        }
        self.init(stills: stills.mapValues { AvatarArt.crop($0, to: box) },
                  loops: loops.mapValues { AvatarFrames(images: $0.images.map { AvatarArt.crop($0, to: box) }, delays: $0.delays) },
                  block: block)
    }
}

public enum AvatarArt {
    /// Every frame of a picture, one for a still, with how long each shows.
    public static func frames(_ data: Data) -> AvatarFrames? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        var images: [CGImage] = []
        var delays: [Double] = []
        for index in 0..<count {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            images.append(image)
            delays.append(delay(source, index))
        }
        return images.isEmpty ? nil : AvatarFrames(images: images, delays: delays)
    }

    private static func delay(_ source: CGImageSource, _ index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        for key in [kCGImagePropertyPNGDictionary, kCGImagePropertyWebPDictionary, kCGImagePropertyGIFDictionary] {
            guard let frame = properties[key] as? [CFString: Any] else { continue }
            let unclamped = (frame[kCGImagePropertyAPNGUnclampedDelayTime] ?? frame[kCGImagePropertyWebPUnclampedDelayTime]
                ?? frame[kCGImagePropertyGIFUnclampedDelayTime]) as? Double
            let clamped = (frame[kCGImagePropertyAPNGDelayTime] ?? frame[kCGImagePropertyWebPDelayTime]
                ?? frame[kCGImagePropertyGIFDelayTime]) as? Double
            if let time = unclamped ?? clamped, time > 0 { return time }
        }
        return 0.1
    }

    /// The pixels of an image, RGBA, top row first.
    static func pixels(_ image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? data : nil
    }

    /// The part of an image that is not see-through, as parts of its width and height from its top-left corner.
    public static func opaque(_ image: CGImage) -> CGRect? {
        guard let data = pixels(image) else { return nil }
        let width = image.width, height = image.height
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where data[(y * width + x) * 4 + 3] > 16 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top else { return nil }
        return CGRect(x: Double(left) / Double(width), y: Double(top) / Double(height),
                      width: Double(right - left + 1) / Double(width), height: Double(bottom - top + 1) / Double(height))
    }

    /// The size, in the image's pixels, of one pixel of pixel art scaled up with no smoothing: the largest size every
    /// run of one color along the rows is a whole number of. Nil when it is under 3, as a photo or a smooth drawing.
    public static func block(_ image: CGImage) -> Int? {
        guard let data = pixels(image) else { return nil }
        let width = image.width, height = image.height
        var size = 0
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        for y in stride(from: 0, to: height, by: max(1, height / 64)) {
            var run = 0
            var last: UInt32?
            for x in 0..<width {
                let i = (y * width + x) * 4
                let pixel = UInt32(data[i]) << 24 | UInt32(data[i + 1]) << 16 | UInt32(data[i + 2]) << 8 | UInt32(data[i + 3])
                if pixel == last { run += 1; continue }
                // Runs that touch the image's edge or are see-through can be any length.
                if let last, last & 0xFF > 16, run > 0, x - run > 0 { size = gcd(size, run) }
                last = pixel
                run = 1
            }
        }
        return size >= 3 ? size : nil
    }

    /// The image cut to a box given as parts of its size, from its top-left corner.
    public static func crop(_ image: CGImage, to box: CGRect) -> CGImage {
        let width = Double(image.width), height = Double(image.height)
        let rect = CGRect(x: (box.minX * width).rounded(.down), y: (box.minY * height).rounded(.down),
                          width: (box.width * width).rounded(.up), height: (box.height * height).rounded(.up))
        return image.cropping(to: rect) ?? image
    }

    /// How tall to draw pixel art so each of its pixels covers a whole number of the screen's: the height nearest
    /// `target` points, given one pixel as a part of the height (`block`) and the screen's points to pixels.
    public static func crisp(_ target: Double, block: Double?, scale: Double) -> Double {
        guard let block, block > 0, scale > 0 else { return target }
        let blocks = 1 / block
        let each = max(1, (target * scale / blocks).rounded())
        return each * blocks / scale
    }
}
#endif
