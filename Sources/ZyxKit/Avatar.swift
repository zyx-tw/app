#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Kilo's look: one avatar is a folder of named states, each a still and, later, a short loop, with the manifest
/// that names them (`manifest.json`). kilod keeps the one in use; the phone and the Mac read it from there.
/// Made by the avatar skill (zyx plugin), or from one photo the person picks.
public struct AvatarManifest: Codable, Equatable, Sendable {
    public struct Look: Codable, Equatable, Sendable {
        /// A square picture: a character on a transparent PNG (`cutout`), or a photo.
        public var still: String
        /// The state's loop: an animated PNG or WebP (a character's frames, drawn by the apps), or a square MP4.
        public var loop: String?

        public init(still: String, loop: String? = nil) {
            self.still = still
            self.loop = loop
        }
    }

    public var v: Int
    public var name: String
    /// The words the skill made the character from, so a new state keeps its style. Not drawn.
    public var style: String?
    /// The circle's fill under a photo, `#RRGGBB`. A cut-out character has no circle.
    public var background: String
    /// The stills are a character with real transparency, drawn as they are: no circle, plate or mask.
    public var cutout: Bool?
    /// The stills are pixel art, scaled with no smoothing.
    public var pixel: Bool?
    public var states: [String: Look]

    public init(name: String = "Kilo", style: String? = nil, background: String, cutout: Bool? = nil,
                pixel: Bool? = nil, states: [String: Look]) {
        v = 1
        self.name = name
        self.style = style
        self.background = background
        self.cutout = cutout
        self.pixel = pixel
        self.states = states
    }

    #if canImport(CoreGraphics)
    /// Whether the still's top-left pixel is see-through: a character keyed to real alpha, not a photo.
    public static func clearCorner(_ image: CGImage) -> Bool {
        guard image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst,
              let crop = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)) else { return false }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[3] < 16
    }
    #endif

    /// The states Kilo can be in, as the sidebar shows them. `idle` alone must be there; any other falls back to it.
    public static let names = ["idle", "working", "waiting", "sleeping"]
    /// What a whole avatar may weigh, and one loop.
    public static let mostBytes = 8 * 1024 * 1024
    public static let mostLoopBytes = 1024 * 1024

    /// The still for a state, or `idle`'s when it has none.
    public func still(_ state: String) -> String {
        states[state]?.still ?? states["idle"]!.still
    }

    /// Every file it names, once.
    public var files: [String] {
        Array(Set(states.values.flatMap { [$0.still] + ($0.loop.map { [$0] } ?? []) })).sorted()
    }

    /// Why it cannot be used, given each file's size in bytes, or nil when it can.
    public func problem(sizes: [String: Int]) -> String? {
        guard v == 1 else { return "v must be 1" }
        guard !name.isEmpty, name.count <= 40 else { return "name must be 1 to 40 characters" }
        guard background.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil else { return "background must be #RRGGBB" }
        guard states["idle"] != nil else { return "states.idle is required" }
        if let other = states.keys.first(where: { !Self.names.contains($0) }) { return "unknown state \(other)" }
        for (state, look) in states {
            guard Self.isStill(look.still) else { return "\(state).still must be a .png or .jpg file name" }
            if let loop = look.loop {
                guard Self.isLoop(loop) else { return "\(state).loop must be a .apng, .webp or .mp4 file name" }
                guard let size = sizes[loop] else { return "missing \(loop)" }
                guard size <= Self.mostLoopBytes else { return "\(loop) is over 1 MB" }
            }
            guard sizes[look.still] != nil else { return "missing \(look.still)" }
        }
        guard files.reduce(0, { $0 + (sizes[$1] ?? 0) }) <= Self.mostBytes else { return "the avatar is over 8 MB" }
        return nil
    }

    /// A file name an avatar may hold: lowercase letters, digits and dashes, then its type.
    public static func isFile(_ name: String) -> Bool { isStill(name) || isLoop(name) }
    static func isStill(_ name: String) -> Bool { name.wholeMatch(of: /[a-z0-9-]{1,64}\.(png|jpg)/) != nil }
    static func isLoop(_ name: String) -> Bool { name.wholeMatch(of: /[a-z0-9-]{1,64}\.(mp4|apng|webp)/) != nil }

    /// A file's type, by its name.
    public static func type(_ name: String) -> String {
        switch name.split(separator: ".").last {
        case "png": "image/png"
        case "jpg": "image/jpeg"
        case "apng": "image/apng"
        case "webp": "image/webp"
        default: "video/mp4"
        }
    }

    /// The avatar skill's loops, as its manifest names them apart (`"animated": {"<state>": "animated/<file>"}`):
    /// each state's own, taken in as `loop-<state>.<type>`, an animated PNG before a WebP of the same frames. Read by
    /// `read`, so the file it names is checked by the same rules as the rest.
    public static func animated(_ manifest: [String: Any]) -> [String: String] {
        guard let animated = manifest["animated"] as? [String: Any] else { return [:] }
        var loops: [String: String] = [:]
        for state in names {
            guard let path = animated[state] as? String, !path.hasPrefix("/"), !path.contains("..") else { continue }
            loops[state] = path
        }
        return loops
    }

    /// The state Kilo is in, from its conversation: waiting on the person, working, idle, or asleep after a quiet
    /// half hour.
    public static func state(of session: RemoteSession, now: Date = .now) -> String {
        if session.waiting { return "waiting" }
        if session.working || session.background { return "working" }
        let quiet = now.timeIntervalSince1970 - session.since / 1000
        return quiet > 30 * 60 ? "sleeping" : "idle"
    }
}

/// The avatar in use, as kilod answers it: nil `manifest` is the default look (the zyx mark). `id` changes with
/// every new avatar, so a client keeps its pictures until it does.
public struct RemoteAvatar: Codable, Equatable, Sendable {
    public let id: String?
    public let manifest: AvatarManifest?

    public init(id: String?, manifest: AvatarManifest?) {
        self.id = id
        self.manifest = manifest
    }
}

/// A photo the person picks for Kilo: a square JPEG or PNG the phone already cut and scaled.
public enum AvatarPhoto {
    public static let limit = 2 * 1024 * 1024

    /// The file name it is kept under, from its first bytes; nil for anything else.
    public static func name(_ data: Data) -> String? {
        guard data.count > 8, data.count <= limit else { return nil }
        let head = [UInt8](data.prefix(8))
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "photo.jpg" }
        if head == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] { return "photo.png" }
        return nil
    }
}
