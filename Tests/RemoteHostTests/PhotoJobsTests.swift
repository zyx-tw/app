import Foundation
import Testing
@testable import RemoteHost
import ZyxKit

private let id = "6D98CE27-919E-43AC-A012-567C62F3ACC9"

/// A picture is kept as a file of its own, and the answer kept without it, so every `GET /photos` reads little.
@Test func aPictureIsKeptApartFromTheAnswer() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("photos-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let jobs = PhoneJobs(folder: folder)
    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
    let old = folder.appendingPathComponent("pictures/OLD.jpg")
    let done = PhotoDone(job: id, ok: true, assets: [PhotoAsset(id: "A/L0/001", date: nil, kind: "photo", width: 1, height: 1)],
                         picture: jpeg.base64EncodedString())
    #expect(PhotoJobs.took(PhotoResults(done: [done]), into: jobs, now: Date()))
    let picture = folder.appendingPathComponent("pictures/\(id).jpg")
    #expect(FileManager.default.contents(atPath: picture.path) == jpeg)
    let mode = (try FileManager.default.attributesOfItem(atPath: picture.path)[.posixPermissions] as? Int) ?? 0
    #expect(mode == 0o600)
    let stored = try String(contentsOf: folder.appendingPathComponent("done.jsonl"), encoding: .utf8)
    #expect(stored.contains(id) && !stored.contains("picture"))
    // A day later the next answer sweeps it away.
    try Data([0xFF, 0xD8, 0xFF]).write(to: old)
    let later = Date().addingTimeInterval(PhotoJobs.keep + 60)
    #expect(PhotoJobs.took(PhotoResults(done: [PhotoDone(job: UUID().uuidString, ok: true)]), into: jobs, now: later))
    #expect(!FileManager.default.fileExists(atPath: picture.path) && !FileManager.default.fileExists(atPath: old.path))
}
