import AppKit
import SwiftUI

/// The terminal's own font, read from Ghostty's config, so the window reads like the terminal it replaces.
enum Mono {
    static let family: String? = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for path in [".config/ghostty/config", "Library/Application Support/com.mitchellh.ghostty/config"] {
            guard let text = try? String(contentsOf: home.appending(path: path), encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0] == "font-family", !parts[1].isEmpty {
                    return parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
        }
        return nil
    }()

    static func nsFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let bold = weight >= .semibold
        if let family, let font = NSFontManager.shared.font(withFamily: family, traits: bold ? .boldFontMask : [],
                                                             weight: bold ? 9 : 5, size: size) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func font(_ size: CGFloat, weight: NSFont.Weight = .regular) -> Font {
        Font(nsFont(size, weight: weight))
    }

    static let size: CGFloat = 13
    static let body = font(size)

    /// One terminal cell: an ASCII glyph's advance (a CJK font's widest glyph is two cells) by one line.
    static let cell: CGSize = {
        let font = nsFont(size)
        let width = ("M" as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: width, height: ceil(NSLayoutManager().defaultLineHeight(for: font)))
    }()
}
