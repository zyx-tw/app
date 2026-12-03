import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// A picture or a file waiting in the composer. A picture goes to Claude in the message itself; any other file is
/// copied to the session's machine first, and the message names where it is there.
struct Attachment: Identifiable {
    let id = UUID()
    let name: String
    let kind: Kind
    /// What the composer and the conversation show for it: the picture, or a file's icon until its first page is drawn.
    var preview: NSImage?
    /// Its mark in the composer's words, such as `[image 2]`: deleting the mark takes the attachment off.
    var tag = ""

    enum Kind {
        case picture(mediaType: String, data: Data)
        case file(URL)
    }

    /// A file's first page, as Quick Look draws it: a PDF, a Word or Excel file, a slide deck.
    static func page(_ url: URL) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 480, height: 480), scale: 2,
                                                   representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }

    var isPicture: Bool { if case .picture = kind { true } else { false } }

    /// The largest file Desk copies to the session's machine.
    static let largest = 50_000_000

    /// A file from Finder: a picture Claude can read becomes one; anything else is copied over as it is.
    static func from(_ url: URL) -> Attachment? {
        guard url.isFileURL, !url.hasDirectoryPath else { return nil }
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true, type?.conforms(to: .pdf) != true,
           let image = NSImage(contentsOf: url), let picture = picture(image, name: url.lastPathComponent) {
            return picture
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= largest else { return nil }
        return Attachment(name: url.lastPathComponent, kind: .file(url), preview: NSWorkspace.shared.icon(forFile: url.path))
    }

    /// A picture, made small enough for Claude: at most 2000 points on its long side and under 3.75 MB, as PNG when
    /// that fits and as JPEG otherwise.
    static func picture(_ image: NSImage, name: String) -> Attachment? {
        guard var rep = bitmap(image) else { return nil }
        let long = max(rep.pixelsWide, rep.pixelsHigh)
        if long > 2000, let smaller = resized(rep, by: 2000 / CGFloat(long)) { rep = smaller }
        let limit = 3_750_000
        if let png = rep.representation(using: .png, properties: [:]), png.count <= limit {
            return Attachment(name: name, kind: .picture(mediaType: "image/png", data: png), preview: Thumbnail.of(png) ?? image)
        }
        for quality in [0.85, 0.7, 0.5] {
            if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]), jpeg.count <= limit {
                return Attachment(name: name, kind: .picture(mediaType: "image/jpeg", data: jpeg), preview: Thumbnail.of(jpeg) ?? image)
            }
        }
        return nil
    }

    /// What the pasteboard holds that the composer takes: files copied in Finder, or a picture (a screenshot, an image
    /// copied in a browser). A picture whose only text is a link or a path still counts as a picture; any other text is
    /// left to the text field, since a word processor also puts a picture of its text on the pasteboard.
    static func fromPasteboard(_ board: NSPasteboard = .general) -> [Attachment] {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls.compactMap(from) }
        guard board.availableType(from: [.png, .tiff]) != nil else { return [] }
        if let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           text.contains(where: \.isWhitespace) || !(text.contains("://") || text.hasPrefix("/")) { return [] }
        guard let image = (board.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first else { return [] }
        return picture(image, name: "Image").map { [$0] } ?? []
    }

    private static func bitmap(_ image: NSImage) -> NSBitmapImageRep? {
        if let rep = image.representations.first as? NSBitmapImageRep, rep.pixelsWide > 0 { return rep }
        guard let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)
    }

    private static func resized(_ rep: NSBitmapImageRep, by scale: CGFloat) -> NSBitmapImageRep? {
        let width = Int(CGFloat(rep.pixelsWide) * scale), height = Int(CGFloat(rep.pixelsHigh) * scale)
        guard let cg = rep.cgImage,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map(NSBitmapImageRep.init(cgImage:))
    }
}

extension Host {
    /// Copies a file to the machine, in a folder of its own under `~/.cache/desk/uploads`, and returns the full path
    /// there, or nil when the copy failed.
    static func upload(_ url: URL, to host: String) async -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let safe = String(url.lastPathComponent.map { $0.isLetter || $0.isNumber || ".-_".contains($0) ? $0 : "_" })
        if host == "local" { return url.path }
        let folder = "~/.cache/desk/uploads/" + UUID().uuidString.prefix(8).lowercased()
        let (ok, output) = await run(host, "d=\(folder); mkdir -p $d && cat > $d/\(quote(safe)) && echo $d/\(quote(safe))",
                                     input: data)
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return ok && path.hasPrefix("/") ? path : nil
    }
}

/// A picture as the conversation shows it: decoded once at the size it is drawn, never whole. A screenshot decoded
/// whole holds about 12 MB; this holds under 1 MB.
enum Thumbnail {
    /// The long side in pixels: a picture is drawn at most 240 points wide, on a 2x screen.
    static let largest = 480

    static func of(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: largest,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
    }
}
