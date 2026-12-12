import Foundation
import ZyxKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The app and window the person had in front on the Mac, kept on this host alone: `focus/focus.jsonl` in kilod's
/// state folder, mode 0700, one `FocusSpan` a line as it came. `kilo-day` reads it. Nothing here logs a title.
public enum FocusStore {
    public static let folder = Headless.state.appendingPathComponent("focus")

    /// Appends a report; false when it could not be written whole.
    public static func take(_ spans: [FocusSpan]) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid()
        else { return false }
        chmod(folder.path, 0o700)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var out = Data()
        for span in spans {
            guard let line = try? encoder.encode(span) else { return false }
            out.append(line)
            out.append(0x0A)
        }
        let file = open(folder.appendingPathComponent("focus.jsonl").path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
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
