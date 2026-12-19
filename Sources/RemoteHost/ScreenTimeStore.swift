import Foundation
import ZyxKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The day's screen time marks the zyx app sent (`ScreenTimeMark`), kept on this host alone:
/// `screentime/marks.jsonl` in kilod's state folder, mode 0700, one mark a line as it came; `kilo-screentime` reads
/// it, a mark sent again (the same day and minutes) counting once. Nothing here logs a time or a total.
public enum ScreenTimeStore {
    public static let folder = Headless.state.appendingPathComponent("screentime")
    /// Written by `kilo-screentime` when Kilo first asks: the app asks the person for Screen Time only then.
    static var wantedFile: URL { folder.appendingPathComponent("wanted") }

    public static var wanted: Bool { FileManager.default.fileExists(atPath: wantedFile.path) }

    /// Appends an upload; false when it could not be written whole.
    public static func take(_ upload: ScreenTimeUpload) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid()
        else { return false }
        chmod(folder.path, 0o700)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var out = Data()
        for mark in upload.marks {
            guard let line = try? encoder.encode(mark) else { return false }
            out.append(line)
            out.append(0x0A)
        }
        let file = open(folder.appendingPathComponent("marks.jsonl").path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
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
