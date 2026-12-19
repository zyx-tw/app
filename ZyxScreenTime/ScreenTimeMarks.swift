import Foundation

/// The screen time marks waiting in the app group `group.tw.zyx.app`, between the monitor extension that writes them
/// and the app that sends them to kilod. The monitor appends a line to `ScreenTime/marks.jsonl`; the app first moves
/// that file aside (a rename, so a mark written meanwhile starts a new file), sends each file moved aside, and removes
/// one only after kilod took it. Compiled into the app and the monitor extension.
enum ScreenTimeMarks {
    nonisolated(unsafe) static var root: URL? =
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.tw.zyx.app")

    static var folder: URL? { root?.appendingPathComponent("ScreenTime", isDirectory: true) }

    /// The day the schedule counts in, in the phone's own time zone.
    static func day(of date: Date = Date()) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The monitor's part: one mark, appended.
    static func add(_ mark: ScreenTimeMark) {
        guard let folder, var line = try? JSONEncoder().encode(mark) else { return }
        line.append(0x0A)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("marks.jsonl")
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: file)
        }
    }

    /// The app's part: the files waiting to go, oldest first, the one the monitor writes to moved aside first.
    static func waiting() -> [URL] {
        guard let folder else { return [] }
        let manager = FileManager.default
        let open = folder.appendingPathComponent("marks.jsonl")
        if manager.fileExists(atPath: open.path) {
            let stamp = String(format: "%.0f", Date().timeIntervalSince1970 * 1000)
            try? manager.moveItem(at: open, to: folder.appendingPathComponent("sending-\(stamp)-\(UUID().uuidString).jsonl"))
        }
        let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("sending-") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The marks of a file moved aside; a line that does not read is left out.
    static func marks(in file: URL) -> [ScreenTimeMark] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(ScreenTimeMark.self, from: Data($0)) }
    }
}
