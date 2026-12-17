import Foundation
import ZyxKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The motion activity changes the zyx app read, kept on this host alone: `motion/motion.jsonl` in kilod's state
/// folder, mode 0700, one `MotionChange` a line as it came; `kilo-motion` reads it, a change sent again (the same
/// start) counting once. Nothing here logs a time or a kind.
public enum MotionStore {
    public static let folder = Headless.state.appendingPathComponent("motion")
    /// Written by `kilo-motion` when Kilo first asks: the app asks the person for Motion & Fitness only then.
    static var wantedFile: URL { folder.appendingPathComponent("wanted") }

    public static var wanted: Bool { FileManager.default.fileExists(atPath: wantedFile.path) }

    /// Appends an upload; false when it could not be written whole.
    public static func take(_ upload: MotionUpload) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid()
        else { return false }
        chmod(folder.path, 0o700)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var out = Data()
        for change in upload.changes {
            guard let line = try? encoder.encode(change) else { return false }
            out.append(line)
            out.append(0x0A)
        }
        let file = open(folder.appendingPathComponent("motion.jsonl").path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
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
