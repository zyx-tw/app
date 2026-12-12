import Foundation
import ZyxKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// What the zyx app read from Apple Health, kept on this host alone: `health/` in kilod's state folder, mode
/// 0700. Each upload is appended as it came, one JSON line per item, to a file named by its shape (`hours.jsonl`,
/// `samples.jsonl`, `deleted.jsonl`); `kilo-health` reads them, the last line for an hour or a UUID winning.
/// The meals Kilo queues for the phone to write into Health are kept here too (`dueMeals`).
/// Nothing here logs a value.
public enum HealthStore {
    public static let folder = Headless.state.appendingPathComponent("health")
    /// Written by `kilo-health` when Kilo first asks: the app asks the person for Health only then.
    static var wantedFile: URL { folder.appendingPathComponent("wanted") }

    public static var wanted: Bool { FileManager.default.fileExists(atPath: wantedFile.path) }

    /// Appends an upload; false when it could not be written whole.
    public static func take(_ upload: HealthUpload) -> Bool {
        guard prepare() else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func lines<T: Encodable>(_ items: [T]) -> Data? {
            var out = Data()
            for item in items {
                guard let line = try? encoder.encode(item) else { return nil }
                out.append(line)
                out.append(0x0A)
            }
            return out
        }
        struct Gone: Encodable { let id: String }
        guard let hours = lines(upload.hours), let samples = lines(upload.samples),
              let deleted = lines(upload.deleted.map(Gone.init)) else { return false }
        return append(hours, to: "hours.jsonl") && append(samples, to: "samples.jsonl") && append(deleted, to: "deleted.jsonl")
    }

    /// The meal jobs `kilo-health meal` queued (`meals.jsonl`, one `MealJob` a line) and what the phone did with them
    /// (`meals-done.jsonl`, one `MealDone` a line, written here). A job is due while it is the newest version of its
    /// meal and the phone has not answered that version. Oldest first.
    public static func dueMeals() -> [MealJob] {
        let decoder = JSONDecoder()
        func read<T: Decodable>(_ name: String, as: T.Type) -> [T] {
            guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path) else { return [] }
            return data.split(separator: 0x0A).compactMap { try? decoder.decode(T.self, from: Data($0)) }
        }
        var newest: [String: (job: MealJob, order: Int)] = [:]
        for (order, job) in read("meals.jsonl", as: MealJob.self).enumerated() where job.valid {
            if let kept = newest[job.id], kept.job.version >= job.version { continue }
            newest[job.id] = (job, order)
        }
        let answered = Set(read("meals-done.jsonl", as: MealDone.self).map { "\($0.id)#\($0.version)" })
        return newest.values.filter { !answered.contains("\($0.job.id)#\($0.job.version)") }
            .sorted { $0.order < $1.order }.prefix(MealQueue.most).map(\.job)
    }

    /// Keeps what the phone did with its jobs; false when it could not be written whole.
    public static func took(_ results: MealResults) -> Bool {
        guard prepare() else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var out = Data()
        for done in results.done {
            guard let line = try? encoder.encode(done) else { return false }
            out.append(line)
            out.append(0x0A)
        }
        return append(out, to: "meals-done.jsonl")
    }

    /// The folder, made if missing, or false when what is there is not a plain folder of this user's.
    private static func prepare() -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid()
        else { return false }
        chmod(folder.path, 0o700)
        return true
    }

    private static func append(_ data: Data, to name: String) -> Bool {
        guard !data.isEmpty else { return true }
        let path = folder.appendingPathComponent(name).path
        let file = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        return data.withUnsafeBytes { bytes in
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
