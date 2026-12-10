import Foundation
import Photos
import ZyxUI

extension SaveVideo {
    /// The iPhone saves a video from a page or a reply to Photos. It asks only to add, never to read the library.
    static let photos = SaveVideo(label: "存到照片", takes: { $0.pathExtension.lowercased() == "mp4" }) { url in
        let file = try await VideoFile.fetch(url)
        defer { try? FileManager.default.removeItem(at: file) }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw VideoFile.Refused() }
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: file)
        }
    }
}

/// A video fetched to a file of its own name, which Photos reads by its extension.
enum VideoFile {
    struct Refused: Error {}
    struct Failed: Error {}

    static func fetch(_ url: URL) async throws -> URL {
        let (temp, response) = try await URLSession.shared.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { throw Failed() }
        let file = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
            .appending(path: url.lastPathComponent)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: temp, to: file)
        return file
    }
}
