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

protocol PhoneJob: Decodable {
    var id: String { get }
    var until: Double { get }
    var valid: Bool { get }
}

extension AgendaJob: PhoneJob {}
extension ContactJob: PhoneJob {}

/// A queue of jobs a command on kilo writes for the zyx app, and the app's answers. `jobs.jsonl` holds one job a line,
/// written by the command; `done.jsonl` one answer a line, written here. A job is due until it is answered or its
/// `until` passes.
struct PhoneJobs: Sendable {
    let folder: URL

    init(name: String) { folder = Headless.state.appendingPathComponent(name) }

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
