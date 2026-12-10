import Foundation
import ZyxUI

extension SaveVideo {
    /// The Mac saves a video from a page or a reply to Downloads, under its own name, never over another file.
    /// It opens no window: the file is simply there.
    static let downloads = SaveVideo(label: "Save to Downloads") { url in
        let (temp, response) = try await URLSession.shared.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { throw URLError(.badServerResponse) }
        let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try FileManager.default.moveItem(at: temp, to: free(url.lastPathComponent, in: folder))
    }

    /// `name` in `folder`, or `name 2`, `name 3` and on when it is taken.
    static func free(_ name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appending(path: name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: "\(base) \(number)" + (ext.isEmpty ? "" : ".\(ext)"))
            number += 1
        }
        return candidate
    }
}
