import Foundation
import ZyxKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The reminders and calendar jobs `kilo-agenda` queues for the zyx app, and what the app answered, kept on this host
/// alone: `agenda/` in kilod's state folder, mode 0700 (`PhoneJobs`). The answers hold titles and places: nothing
/// here logs one.
public enum AgendaStore {
    static let jobs = PhoneJobs(name: "agenda")
    public static var folder: URL { jobs.folder }

    /// The jobs due now, oldest first.
    public static func due(now: Date = Date()) -> [AgendaJob] {
        jobs.due(AgendaJob.self, most: AgendaQueue.most, now: now)
    }

    /// Keeps what the phone did with its jobs; false when it could not be written whole.
    public static func took(_ results: AgendaResults) -> Bool { jobs.took(results.done) }
}

/// The contacts jobs `kilo-contacts` queues for the zyx app, and what the app answered: `contacts/` in kilod's state
/// folder, mode 0700 (`PhoneJobs`). The answers hold names, numbers and addresses: nothing here logs one.
public enum ContactJobs {
    static let jobs = PhoneJobs(name: "contacts")

    public static func due(now: Date = Date()) -> [ContactJob] {
        jobs.due(ContactJob.self, most: ContactQueue.most, now: now)
    }

    public static func took(_ results: ContactResults) -> Bool { jobs.took(results.done) }
}

/// The photo jobs `kilo-photos` queues for the zyx app, and what the app answered: `photos/` in kilod's state folder,
/// mode 0700 (`PhoneJobs`). The answers hold places and album titles: nothing here logs one. A picture `look` brought
/// is kept apart, as `pictures/<job>.jpg` (mode 0600), so `done.jsonl`, which every `GET /photos` reads, stays
/// small; pictures older than a day are removed at the next answer.
public enum PhotoJobs {
    static let jobs = PhoneJobs(name: "photos")
    static let keep: TimeInterval = 86400

    public static func due(now: Date = Date()) -> [PhotoJob] {
        jobs.due(PhotoJob.self, most: PhotoQueue.most, now: now)
    }

    public static func took(_ results: PhotoResults, now: Date = Date()) -> Bool { took(results, into: jobs, now: now) }

    static func took(_ results: PhotoResults, into jobs: PhoneJobs, now: Date) -> Bool {
        var kept: [PhotoDone] = []
        for var done in results.done {
            if let picture = done.picture {
                guard let data = Data(base64Encoded: picture), jobs.keep(data, as: "pictures/\(done.job.uppercased()).jpg")
                else { return false }
                done.picture = nil
            }
            kept.append(done)
        }
        jobs.sweep("pictures", olderThan: now.addingTimeInterval(-keep))
        return jobs.took(kept)
    }
}

/// The music jobs `kilo-music` queues for the zyx app, and what the app answered: `music/` in kilod's state folder,
/// mode 0700 (`PhoneJobs`). The answers hold song and playlist titles and what the person played: nothing here logs
/// one.
public enum MusicJobs {
    static let jobs = PhoneJobs(name: "music")

    public static func due(now: Date = Date()) -> [MusicJob] {
        jobs.due(MusicJob.self, most: MusicQueue.most, now: now)
    }

    public static func took(_ results: MusicResults) -> Bool { jobs.took(results.done) }
}

/// The Bluetooth jobs `kilo-bluetooth` queues for the zyx app, and what the app answered: `bluetooth/` in kilod's state
/// folder, mode 0700 (`PhoneJobs`). The answers hold the names of devices near the person: nothing here logs one.
public enum BluetoothJobs {
    static let jobs = PhoneJobs(name: "bluetooth")

    public static func due(now: Date = Date()) -> [BluetoothJob] {
        jobs.due(BluetoothJob.self, most: BluetoothQueue.most, now: now)
    }

    public static func took(_ results: BluetoothResults) -> Bool { jobs.took(results.done) }
}

/// The home accessory jobs `kilo-home` queues for the zyx app, and what the app answered: `homekit/` in kilod's state
/// folder, mode 0700 (`PhoneJobs`). The answers hold the layout of the person's home: nothing here logs a name.
public enum HomeKitJobs {
    static let jobs = PhoneJobs(name: "homekit")

    public static func due(now: Date = Date()) -> [HomeKitJob] {
        jobs.due(HomeKitJob.self, most: HomeKitQueue.most, now: now)
    }

    public static func took(_ results: HomeKitResults) -> Bool { jobs.took(results.done) }
}

protocol PhoneJob: Decodable {
    var id: String { get }
    var until: Double { get }
    var valid: Bool { get }
}

extension AgendaJob: PhoneJob {}
extension ContactJob: PhoneJob {}
extension PhotoJob: PhoneJob {}
extension MusicJob: PhoneJob {}
extension BluetoothJob: PhoneJob {}
extension HomeKitJob: PhoneJob {}

/// A queue of jobs a command on kilo writes for the zyx app, and the app's answers. `jobs.jsonl` holds one job a line,
/// written by the command; `done.jsonl` one answer a line, written here. A job is due until it is answered or its
/// `until` passes.
struct PhoneJobs: Sendable {
    let folder: URL

    init(name: String) { folder = Headless.state.appendingPathComponent(name) }
    init(folder: URL) { self.folder = folder }

    func due<Job: PhoneJob>(_ type: Job.Type, most: Int, now: Date) -> [Job] {
        let answered = Set(read("done.jsonl", as: Done.self).map(\.job))
        var seen = Set<String>()
        var due: [Job] = []
        for job in read("jobs.jsonl", as: Job.self) where job.valid && job.until > now.timeIntervalSince1970 {
            guard !answered.contains(job.id), seen.insert(job.id).inserted else { continue }
            due.append(job)
            if due.count == most { break }
        }
        return due
    }

    func took<Answer: Encodable>(_ answers: [Answer]) -> Bool {
        guard prepare() else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var out = Data()
        for answer in answers {
            guard let line = try? encoder.encode(answer) else { return false }
            out.append(line)
            out.append(0x0A)
        }
        return append(out)
    }

    /// Writes a file under the folder (a name the caller made from a checked job id), mode 0600, whole or not at all.
    func keep(_ data: Data, as name: String) -> Bool {
        guard prepare() else { return false }
        let file = folder.appendingPathComponent(name)
        let parent = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(parent.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid()
        else { return false }
        let part = file.path + ".part"
        unlink(part)
        let fd = open(part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let wrote = Self.writeAll(fd, data)
        close(fd)
        guard wrote, rename(part, file.path) == 0 else { unlink(part); return false }
        return true
    }

    /// Removes the plain files in a subfolder last changed before `date`.
    func sweep(_ name: String, olderThan date: Date) {
        let dir = folder.appendingPathComponent(name)
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let path = dir.appendingPathComponent(entry).path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let changed = attributes[.modificationDate] as? Date, changed < date else { continue }
            unlink(path)
        }
    }

    /// Only the job's id, so an answer's items are not decoded to find what was answered.
    private struct Done: Decodable { let job: String }

    private func read<T: Decodable>(_ name: String, as: T.Type) -> [T] {
        let decoder = JSONDecoder()
        guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(T.self, from: Data($0)) }
    }

    /// The folder, made if missing, or false when what is there is not a plain folder of this user's.
    private func prepare() -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid()
        else { return false }
        chmod(folder.path, 0o700)
        return true
    }

    private func append(_ data: Data) -> Bool {
        let path = folder.appendingPathComponent("done.jsonl").path
        let file = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        return Self.writeAll(file, data)
    }

    private static func writeAll(_ file: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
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
