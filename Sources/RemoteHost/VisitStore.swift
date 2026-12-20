import Foundation
import ZyxKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The visits the zyx app saw, kept on this host alone: `location/visits.jsonl` in kilod's state folder, mode 0700,
/// one `Visit` a line as it came; `kilo-places` reads it, the last line for an id winning. The points between them go
/// beside it in `location/points.jsonl`. Nothing here logs a place.
public enum VisitStore {
    public static let folder = Headless.state.appendingPathComponent("location")
    /// Written by `kilo-places` when Kilo first asks: the app asks the person for location only then.
    static var wantedFile: URL { folder.appendingPathComponent("wanted") }

    public static var wanted: Bool { FileManager.default.fileExists(atPath: wantedFile.path) }

    /// Appends an upload; false when it could not be written whole.
    public static func take(_ upload: VisitUpload) -> Bool { append(upload.visits, to: "visits.jsonl") }

    /// Appends a page of points to `location/points.jsonl`, one `LocationPoint` a line; `kilo-life` reads it.
    public static func take(_ upload: PointUpload) -> Bool { append(upload.points, to: "points.jsonl") }

    private static func append<Row: Encodable>(_ rows: [Row], to name: String) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid()
        else { return false }
        chmod(folder.path, 0o700)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var out = Data()
        for row in rows {
            guard let line = try? encoder.encode(row) else { return false }
            out.append(line)
            out.append(0x0A)
        }
        let file = open(folder.appendingPathComponent(name).path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        return out.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = write(file, bytes.baseAddress! + offset, bytes.count - offset)
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }
}
