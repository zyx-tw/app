import Foundation
import ZyxKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The phone's remote, without its listener: lists kilod's tabs, reads one's conversation, sends it a message,
/// opens a new one. kilod's listener hands each request here, so the gate is one piece of code.
///
/// Whoever reaches this can type into sessions that run commands, so it is a remote shell and is guarded as one:
/// - The listener takes the host's tailnet address only, through the tailnet's own interface.
/// - Each caller's address must be the owner's own phone or tablet, as Tailscale itself says (`tailscale
///   whois`): the same user, not a tagged machine, running iOS.
/// - Each request carries the token in the host's `zyx/remote-token`, under Application Support on the Mac and
///   `~/.local/share` on Linux.
/// - A request names a session by its id. The transcript comes from kilod's own tabs, never from the request.
///
/// Not thread-safe: the listener calls everything but the work an `Answer` hands back on one serial queue.
public final class RemoteServer: @unchecked Sendable {
    public static let port: UInt16 = 9878
    /// For a check, `KILO_TAILSCALE` names a stand-in; the service's kilod, which has no `KILO_SOCKET`, never honors it.
    private static let tailscale = checks("KILO_TAILSCALE") ?? ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale",
                                    "/usr/local/bin/tailscale", "/usr/bin/tailscale"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    /// How long a caller's address stays trusted before Tailscale is asked again.
    private static let trust: TimeInterval = 300

    /// What `decide` answers: at once, or, for work too long for the listener's one queue, later.
    public enum Answer {
        case now(Int, Data)
        /// Later, on the pictures' own queue: one at a time, each read may hold 64 MB.
        case later(@Sendable () -> (Int, Data, String))
        /// Later, on the account's own queue.
        case account(@Sendable () -> (Int, Data, String))
        /// Later, on the connection's own thread, which it may hold up to `PhoneBell.hold` seconds: no queue waits.
        case held(@Sendable () -> (Int, Data, String))
    }

    private var owner: Int64 = 0
    private var trusted: [String: Date] = [:]
    private var token = ""
    /// The names the host gave to uploads, each with the file it wrote: only these may ride a message, and only
    /// while the file there is still that file. Kept on disk, so an upload taken before a restart still rides a
    /// message after it.
    private var issued: [String: Written] = [:]
    /// Takes the iPhone app's device token; nil on a host that sends no pushes.
    private let register: ((RemoteDeviceToken) -> Bool)?
    private let log: @Sendable (String) -> Void

    /// Which file a name was given to: a file put there later under the same name is not it.
    private struct Written: Codable, Equatable {
        let device: Int64
        let inode: UInt64
        let size: Int64

        init(_ info: stat) {
            device = Int64(info.st_dev)
            inode = UInt64(info.st_ino)
            size = Int64(info.st_size)
        }
    }

    public init(register: ((RemoteDeviceToken) -> Bool)? = nil, log: @escaping @Sendable (String) -> Void) {
        self.register = register
        self.log = log
    }

    /// Reads what the server keeps and asks Tailscale who this host is: the address to listen on, or nil while
    /// Tailscale is not up or the token cannot be read. Call again, a minute later, until it answers.
    public func prepare() -> String? {
        issued = Self.loadIssued()
        guard let home = RemoteGate.home(status: Self.ask(["status", "--json"])), let token = Self.loadToken() else { return nil }
        // Whoever was trusted under the last sign-in is asked about again.
        trusted.removeAll()
        owner = home.owner
        self.token = token
        return home.address
    }

    /// Whether a request whose body is longer than a typed one may be read: its head carries the token and it
    /// comes from the owner's device. Asked from the head alone, before the body comes.
    public func mayStream(_ head: RemoteRequest, from address: String) -> Bool {
        RemoteGate.holds(token, headers: head.headers) && mayAsk(address)
    }

    public func decide(_ request: RemoteRequest, from address: String) -> Answer {
        // A picture is read from up to 64 MB of transcript: off the listener's one queue, so the other requests
        // do not wait behind it. The gate and the session are checked here first.
        if case .image(let id, let row)? = RemoteRoute(method: request.method, path: request.path),
           RemoteGate.holds(token, headers: request.headers) {
            guard mayAsk(address) else {
                log("refused: \(address) is not the owner's iOS device")
                return .now(403, Data())
            }
            guard let file = Headless.shared.transcript(id) else { return .now(404, Data()) }
            return .later {
                // A picture says its own type, taken from a fixed list.
                guard let picture = Transcript.image(jsonl: Transcript.tail(of: file, bytes: 64 * 1024 * 1024), row: row)
                else { return (404, Data(), "application/json") }
                return (200, picture.data, picture.type)
            }
        }
        // A file of Kilo's avatar says its own type, as a picture does.
        if case .avatarFile(let name)? = RemoteRoute(method: request.method, path: request.path),
           RemoteGate.holds(token, headers: request.headers) {
            guard mayAsk(address) else {
                log("refused: \(address) is not the owner's iOS device")
                return .now(403, Data())
            }
            return .later {
                guard let (data, type) = AvatarStore.file(name) else { return (404, Data(), "application/json") }
                return (200, data, type)
            }
        }
        // The app in front waits here for a ring, on its connection's own thread.
        if case .wake(let after)? = RemoteRoute(method: request.method, path: request.path),
           RemoteGate.holds(token, headers: request.headers) {
            guard mayAsk(address) else {
                log("refused: \(address) is not the owner's iOS device")
                return .now(403, Data())
            }
            return .held {
                (200, Self.json(PhoneRing(ring: PhoneBell.shared.wait(after: after))), "application/json")
            }
        }
        // The Life page runs `kilo-life`, a tenth of a second on its own thread: off the listener's one queue.
        if case .life? = RemoteRoute(method: request.method, path: request.path), RemoteGate.holds(token, headers: request.headers) {
            guard mayAsk(address) else {
                log("refused: \(address) is not the owner's iOS device")
                return .now(403, Data())
            }
            return .held {
                guard let data = LifeStore.read() else { return (503, Data(), "application/json") }
                return (200, data, "application/json")
            }
        }
        // The account is read from a `claude -p` that takes a few seconds: off the listener's one queue too.
        if case .account? = RemoteRoute(method: request.method, path: request.path), RemoteGate.holds(token, headers: request.headers) {
            guard mayAsk(address) else {
                log("refused: \(address) is not the owner's iOS device")
                return .now(403, Data())
            }
            return .account {
                guard let account = Account.read() else { return (503, Data(), "application/json") }
                return (200, Self.json(account), "application/json")
            }
        }
        // What a session runs with is asked of its Claude Code, which may have to start first: off the queue too.
        if let route = RemoteRoute(method: request.method, path: request.path),
           RemoteGate.holds(token, headers: request.headers) {
            let asks: Bool
            switch route {
            case .controls, .change, .stopTask: asks = true
            default: asks = false
            }
            if asks, !mayAsk(address) {
                log("refused: \(address) is not the owner's iOS device")
                return .now(403, Data())
            }
            if asks, request.path != request.path.lowercased() { return .now(404, Data()) }
            var work: (@Sendable () -> (Int, Data, String))?
            if case .controls(let id) = route {
                work = {
                    guard let controls = Headless.shared.controls(id) else { return (503, Data(), "application/json") }
                    return (200, Self.json(controls), "application/json")
                }
            } else if case .change(let id) = route {
                guard let change = try? JSONDecoder().decode(RemoteChange.self, from: request.body), change.sound
                else { return .now(400, Data()) }
                work = {
                    guard let changed = Headless.shared.change(change, in: id) else { return (409, Data(), "application/json") }
                    return (200, Self.json(changed), "application/json")
                }
            }
            if case .stopTask(let id, let task) = route {
                work = {
                    Headless.shared.stop(task: task, in: id) ? (200, Data("{}".utf8), "application/json")
                        : (409, Data(), "application/json")
                }
            }
            if let work { return .account(work) }
        }
        let (code, body) = decided(request, from: address)
        return .now(code, body)
    }

    /// A queue the phone read: the bell hears it, and a read that hands jobs is logged as a count, so the log shows
    /// when the phone came for a job as well as when it answered.
    private func handed<Job>(_ name: String, _ jobs: [Job]) -> [Job] {
        PhoneBell.shared.fetched()
        if !jobs.isEmpty { log("\(name): handed \(jobs.count)") }
        return jobs
    }

    private func decided(_ request: RemoteRequest, from address: String) -> (Int, Data) {
        // The token first: without it nobody makes this host ask Tailscale anything.
        guard RemoteGate.holds(token, headers: request.headers) else {
            log("refused: no token from \(address)")
            return (403, Data())
        }
        guard mayAsk(address) else {
            log("refused: \(address) is not the owner's iOS device")
            return (403, Data())
        }
        guard let route = RemoteRoute(method: request.method, path: request.path) else { return (404, Data()) }
        if case .push = route {
            // A host that sends no pushes says so.
            guard let register else { return (404, Data()) }
            guard let token = try? JSONDecoder().decode(RemoteDeviceToken.self, from: request.body), token.valid
            else { return (400, Data()) }
            return register(token) ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .health = route {
            guard let upload = try? JSONDecoder().decode(HealthUpload.self, from: request.body), upload.valid
            else { return (400, Data()) }
            let taken = HealthStore.take(upload)
            // Counts alone, never a value.
            log("health: \(upload.hours.count) hours, \(upload.samples.count) samples, \(upload.deleted.count) deleted, "
                + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .healthState = route { return (200, Self.json(HealthState(wanted: HealthStore.wanted))) }
        if case .visits = route {
            guard let upload = try? JSONDecoder().decode(VisitUpload.self, from: request.body), upload.valid
            else { return (400, Data()) }
            let taken = VisitStore.take(upload)
            // A count alone, never a place or a time.
            log("visits: \(upload.visits.count), " + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .visitState = route { return (200, Self.json(VisitState(wanted: VisitStore.wanted))) }
        if case .points = route {
            guard let upload = try? JSONDecoder().decode(PointUpload.self, from: request.body), upload.valid
            else { return (400, Data()) }
            let taken = VisitStore.take(upload)
            // A count alone, never a place or a time.
            log("points: \(upload.points.count), " + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .motion = route {
            guard let upload = try? JSONDecoder().decode(MotionUpload.self, from: request.body), upload.valid
            else { return (400, Data()) }
            let taken = MotionStore.take(upload)
            // A count alone, never a time or a kind.
            log("motion: \(upload.changes.count), " + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .motionState = route { return (200, Self.json(MotionState(wanted: MotionStore.wanted))) }
        if case .screenTime = route {
            guard let upload = try? JSONDecoder().decode(ScreenTimeUpload.self, from: request.body), upload.valid
            else { return (400, Data()) }
            let taken = ScreenTimeStore.take(upload)
            // A count alone, never a time or a total.
            log("screentime: \(upload.marks.count), " + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .screenTimeState = route { return (200, Self.json(ScreenTimeState(wanted: ScreenTimeStore.wanted))) }
        if case .meals = route { return (200, Self.json(MealQueue(jobs: handed("meals", HealthStore.dueMeals())))) }
        if case .mealsDone = route {
            guard let results = try? JSONDecoder().decode(MealResults.self, from: request.body), results.valid
            else { return (400, Data()) }
            let taken = HealthStore.took(results)
            // Counts alone, never a meal.
            log("health: meals \(results.done.filter(\.written).count) written, \(results.done.filter { !$0.written }.count) not, "
                + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .agenda = route { return (200, Self.json(AgendaQueue(jobs: handed("agenda", AgendaStore.due())))) }
        if case .agendaDone = route {
            guard let results = try? JSONDecoder().decode(AgendaResults.self, from: request.body), results.valid
            else { return (400, Data()) }
            let taken = AgendaStore.took(results)
            // Counts alone, never a title.
            log("agenda: \(results.done.filter(\.ok).count) done, \(results.done.filter { !$0.ok }.count) not, "
                + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .contacts = route { return (200, Self.json(ContactQueue(jobs: handed("contacts", ContactJobs.due())))) }
        if case .contactsDone = route {
            guard let results = try? JSONDecoder().decode(ContactResults.self, from: request.body), results.valid
            else { return (400, Data()) }
            let taken = ContactJobs.took(results)
            // Counts alone, never a name or a number.
            log("contacts: \(results.done.filter(\.ok).count) done, \(results.done.filter { !$0.ok }.count) not, "
                + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .photos = route { return (200, Self.json(PhotoQueue(jobs: handed("photos", PhotoJobs.due())))) }
        if case .photosDone = route {
            guard let results = try? JSONDecoder().decode(PhotoResults.self, from: request.body), results.valid
            else { return (400, Data()) }
            let taken = PhotoJobs.took(results)
            // Counts alone, never a title or a place.
            log("photos: \(results.done.filter(\.ok).count) done, \(results.done.filter { !$0.ok }.count) not, "
                + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .music = route { return (200, Self.json(MusicQueue(jobs: handed("music", MusicJobs.due())))) }
        if case .musicDone = route {
            guard let results = try? JSONDecoder().decode(MusicResults.self, from: request.body), results.valid
            else { return (400, Data()) }
            let taken = MusicJobs.took(results)
            // Counts alone, never a title.
            log("music: \(results.done.filter(\.ok).count) done, \(results.done.filter { !$0.ok }.count) not, "
                + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .shortcut = route {
            guard let call = try? JSONDecoder().decode(ShortcutCall.self, from: request.body), call.valid
            else { return (400, Data()) }
            let state = Headless.shared.shortcut(call)
            // The kind and what became of it, never the words.
            log("shortcut: \(call.kind.rawValue) \(state)")
            return state == "failed" ? (503, Data()) : (200, Self.json(ShortcutTaken(state: state)))
        }
        if case .shortcutAnswer(let id) = route { return (200, Self.json(Headless.shared.shortcutAnswer(id))) }
        if case .bluetooth = route { return (200, Self.json(BluetoothQueue(jobs: BluetoothJobs.due()))) }
        if case .bluetoothDone = route {
            guard let results = try? JSONDecoder().decode(BluetoothResults.self, from: request.body), results.valid
            else { return (400, Data()) }
            let taken = BluetoothJobs.took(results)
            // Counts alone, never a device's name.
            log("bluetooth: \(results.done.filter(\.ok).count) done, \(results.done.filter { !$0.ok }.count) not, "
                + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        if case .homeKit = route { return (200, Self.json(HomeKitQueue(jobs: HomeKitJobs.due()))) }
        if case .homeKitDone = route {
            guard let results = try? JSONDecoder().decode(HomeKitResults.self, from: request.body), results.valid
            else { return (400, Data()) }
            let taken = HomeKitJobs.took(results)
            // Counts alone, never a home's, a room's or an accessory's name.
            log("homekit: \(results.done.filter(\.ok).count) done, \(results.done.filter { !$0.ok }.count) not, "
                + (taken ? "kept" : "not kept"))
            return taken ? (200, Data("{}".utf8)) : (503, Data())
        }
        // The picture, the account and a session's controls are answered in `decide`, once the gate let them in;
        // here only a refused one arrives.
        return routed(route, request) ?? (404, Data())
    }

    /// The routes kilod's own sessions answer, which run in `stream-json`. Nil for the ones `decide` answers
    /// (the picture, the account and the controls) and for push.
    private func routed(_ route: RemoteRoute, _ request: RemoteRequest) -> (Int, Data)? {
        let sessions = Headless.shared
        // One spelling per conversation: ids are lowercase here, as the list gives them.
        guard request.path == request.path.split(separator: "?", maxSplits: 1).first.map({ $0.lowercased() + request.path.dropFirst($0.count) }) ?? request.path
        else { return (404, Data()) }
        switch route {
        case .list:
            return (200, Self.json(sessions.list()))
        case .commands:
            // The pickers the phone draws itself are no commands to type.
            return (200, Self.json(Commands.list().filter { !Headless.drawn.contains($0.name) }))
        case .create:
            return sessions.create() == nil ? (503, Data()) : (200, Data("{}".utf8))
        case .avatar:
            return (200, Self.json(AvatarStore.current()))
        case .setAvatar:
            switch AvatarStore.photo(request.body) {
            case .success: return (200, Self.json(AvatarStore.current()))
            case .failure: return (400, Data())
            }
        case .resetAvatar:
            return AvatarStore.reset() ? (200, Self.json(AvatarStore.current())) : (503, Data())
        case .board:
            return (200, Self.json(TaskBoard.read()))
        case .home:
            guard let home = sessions.home() else { return (503, Data()) }
            return (200, Self.json(sessions.quietHome(home) ?? home))
        case .history(let id):
            guard var session = sessions.session(id) else { return (404, Data()) }
            var history: RemoteHistory
            if let (file, _) = sessions.file(id) {
                let before = RemoteRoute.before(request.path)
                // In the home conversation the person sees only what is for them: a turn they did not begin shows
                // only Kilo's texts, and is no turn under way. Its earlier conversations read on
                // before it, so a new one does not hide what was said.
                let home = sessions.isHome(id)
                let files = home ? sessions.homeFiles(id) : [file]
                let (data, base) = Transcript.chunk(of: files, before: before)
                // A page that begins inside a turn reads back to that turn's start, so a quiet one hides its tools.
                let head = home ? Transcript.quietHead(of: files, before: base, since: Headless.quietSince,
                                                       open: Headless.openSince, page: data) : nil
                history = Transcript.history(jsonl: data, base: base, switches: sessions.switches(id),
                                             quiet: home ? Headless.quietSince : nil, open: Headless.openSince,
                                             head: head, sentAs: sessions.sentAs())
                if home, before == nil, Transcript.endsQuiet(jsonl: data, since: Headless.quietSince, head: head) {
                    session = Headless.idle(session)
                }
                if before != nil { history.model = nil; history.context = nil }
            } else {
                history = Transcript.history(jsonl: Data())
            }
            history.session = session
            history.controls = true
            history.tasks = sessions.tasks(id)
            if RemoteRoute.before(request.path) == nil, let picked = sessions.model(id) { history.model = picked }
            return Fingerprint.answer(Self.json(history), headers: request.headers)
        case .move(let id):
            guard let place = try? JSONDecoder().decode(RemotePlace.self, from: request.body) else { return (400, Data()) }
            return sessions.move(id, to: place.to) ? (200, Data("{}".utf8)) : (404, Data())
        case .screen(let id):
            guard let pane = sessions.screen(id) else { return (404, Data()) }
            return (200, Self.json(pane))
        case .press(let id):
            guard let press = try? JSONDecoder().decode(RemotePress.self, from: request.body) else { return (400, Data()) }
            let taken = sessions.press(press, in: id)
            // One line each, never what was typed: a question left waiting can then be traced to the phone or here.
            log("press \(press.key.rawValue) tab=\(id) \(taken ? "taken" : "refused")")
            return taken ? (200, Data("{}".utf8)) : (409, Data())
        case .answer(let id):
            guard let answer = try? JSONDecoder().decode(RemoteAnswer.self, from: request.body) else { return (400, Data()) }
            let taken = sessions.answer(answer, in: id)
            log("answer tab=\(id) \(taken ? "taken" : "refused")")
            return taken ? (200, Data("{}".utf8)) : (409, Data())
        case .upload(let id):
            guard sessions.session(id) != nil else { return (404, Data()) }
            guard let ending = RemoteGate.upload(type: request.headers["content-type"], body: request.body),
                  let name = keep(request.body, ending: ending) else { return (400, Data()) }
            return (200, Self.json(RemoteFile(name: name)))
        case .send(let id):
            guard let sent = try? JSONDecoder().decode(RemoteSend.self, from: request.body) else { return (400, Data()) }
            let names = sent.files ?? []
            guard names.count <= RemoteGate.mostFiles, let files = kept(names) else { return (400, Data()) }
            let words = sent.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let text = words.isEmpty && !files.isEmpty ? "" : RemoteGate.message(sent.text) else { return (400, Data()) }
            // A picture goes in the message itself, so the conversation shows it. Any other file goes as its path
            // on this host, which the session may read, then the words.
            var pictures: [(type: String, data: Data)] = []
            var paths: [String] = []
            for (name, file) in zip(names, files) {
                guard let type = Headless.pictures[URL(fileURLWithPath: file).pathExtension], let written = issued[name],
                      written.size <= Int64(Headless.heaviest) else { paths.append(file); continue }
                // A picture that is no longer the upload this host wrote stops the message: its path does not go on.
                guard let data = Self.small(file, written: written) else { return (400, Data()) }
                pictures.append((type, data))
            }
            let message = Self.message(paths: paths, text: text, quote: sent.quote)
            guard sessions.session(id) != nil else { return (404, Data()) }
            return sessions.send(message, pictures: pictures, to: id, uuid: sent.id) ? (200, Data("{}".utf8)) : (409, Data())
        default:
            return nil
        }
    }

    /// The words the phone's message goes to the conversation as: the earlier message it answers first, as a tag
    /// Kilo reads and the apps show above the bubble (`Quote`), then the path of each file that is no picture, then
    /// the words.
    static func message(paths: [String], text: String, quote: Quote?) -> String {
        Quote.wrap((paths + [text]).filter { !$0.isEmpty }.joined(separator: "\n"), quote, typed: text)
    }

    /// The bytes of an upload light enough to ride in a message, read from the one handle that was checked: the
    /// very file this host wrote for it, a plain file of this user's, never a link or a pipe.
    private static func small(_ path: String, written: Written) -> Data? {
        let file = openFile(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, isKind(info, Int32(S_IFREG)), info.st_uid == getuid(), Written(info) == written,
              info.st_size > 0, info.st_size <= Headless.heaviest,
              let data = try? handle.read(upToCount: Headless.heaviest + 1), data.count == Int(info.st_size) else { return nil }
        return data
    }

    /// Where uploads wait: a folder of this user's alone, with no space in its path.
    private static let uploads = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("zyx/remote-uploads")

    private static func isKind(_ info: stat, _ kind: Int32) -> Bool {
        info.st_mode & mode_t(S_IFMT) == mode_t(kind)
    }

    /// Opens a path the way C's `open` does, under its own name so the call does not reach a method.
    private static func openFile(_ path: String, _ flags: Int32, _ mode: mode_t = 0) -> Int32 {
        #if canImport(Darwin)
        Darwin.open(path, flags, mode)
        #else
        Glibc.open(path, flags, mode)
        #endif
    }

    /// The uploads folder, made if missing, or nil when what is there is not a plain folder of this user's.
    private static func uploadsFolder() -> URL? {
        try? FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(uploads.path, &info) == 0, isKind(info, Int32(S_IFDIR)), info.st_uid == getuid() else { return nil }
        chmod(uploads.path, 0o700)
        return uploads
    }

    /// Writes an upload under a name of the host's own choosing and returns the name. Uploads older than a week,
    /// and all but the newest 200, go.
    private func keep(_ body: Data, ending: String) -> String? {
        guard let folder = Self.uploadsFolder() else { return nil }
        let manager = FileManager.default
        let old = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let dated = old.filter { RemoteGate.isUpload($0.lastPathComponent) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (index, entry) in dated.enumerated() where index >= 200 || entry.1 < Date().addingTimeInterval(-7 * 86400) {
            let name = entry.0.lastPathComponent
            // Only a file this host wrote and gave a name to, while it is still that file: a plain file, since
            // `unlink` takes no folder and follows no link. Anything else stays.
            var info = stat()
            if let written = issued[name], lstat(entry.0.path, &info) == 0, Self.isKind(info, Int32(S_IFREG)),
               Written(info) == written {
                unlink(entry.0.path)
                issued[name] = nil
            }
        }
        Self.saveIssued(issued)
        let name = "\(UUID().uuidString.lowercased()).\(ending)"
        // A new file only: never through a link, never over what is there.
        let descriptor = Self.openFile(folder.appendingPathComponent(name).path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard (try? handle.write(contentsOf: body)) != nil, fstat(descriptor, &info) == 0 else {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
            return nil
        }
        issued[name] = Written(info)
        // A name the host could not keep on disk would not survive a restart: it is not given out.
        guard Self.saveIssued(issued) else {
            issued[name] = nil
            unlink(folder.appendingPathComponent(name).path)
            return nil
        }
        return name
    }

    /// The paths of the uploads `names` name, or nil when one is not an upload this host gave that name to, or
    /// the file there is no longer the one it wrote.
    private func kept(_ names: [String]) -> [String]? {
        guard !names.isEmpty else { return [] }
        guard let folder = Self.uploadsFolder() else { return nil }
        var paths: [String] = []
        for name in names {
            let path = folder.appendingPathComponent(name).path
            var info = stat()
            guard RemoteGate.isUpload(name), let written = issued[name], lstat(path, &info) == 0,
                  Self.isKind(info, Int32(S_IFREG)), Written(info) == written else { return nil }
            paths.append(path)
        }
        return paths
    }

    /// The names given out, kept next to the uploads. Its name is no upload's, so pruning skips it.
    private static var issuedFile: URL { uploads.appendingPathComponent("issued.json") }

    /// The names given out before, each only while its file is still the one written.
    private static func loadIssued() -> [String: Written] {
        guard let folder = uploadsFolder() else { return [:] }
        let descriptor = openFile(issuedFile.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        // No list yet: the uploads there are an older zyx's. None of them rides a message, and none is deleted,
        // since nothing says which ones that older zyx wrote. An empty list starts.
        guard descriptor >= 0 else {
            if errno == ENOENT { saveIssued([:]) }
            return [:]
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, isKind(info, Int32(S_IFREG)), info.st_uid == getuid(),
              info.st_size <= 1 << 20, let data = try? handle.read(upToCount: 1 << 20),
              let saved = try? JSONDecoder().decode([String: Written].self, from: data) else { return [:] }
        return saved.filter { name, written in
            var now = stat()
            return RemoteGate.isUpload(name) && lstat(folder.appendingPathComponent(name).path, &now) == 0
                && isKind(now, Int32(S_IFREG)) && Written(now) == written
        }
    }

    /// Written to a new file closed to everyone else, then renamed over the old one.
    @discardableResult
    private static func saveIssued(_ issued: [String: Written]) -> Bool {
        guard let folder = uploadsFolder(), let data = try? JSONEncoder().encode(issued) else { return false }
        let temporary = folder.appendingPathComponent("issued.json.new")
        unlink(temporary.path)
        let descriptor = openFile(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard (try? handle.write(contentsOf: data)) != nil, rename(temporary.path, issuedFile.path) == 0 else {
            unlink(temporary.path)
            return false
        }
        return true
    }

    /// Whether the caller is one of the owner's own devices on the tailnet.
    private func mayAsk(_ address: String) -> Bool {
        let address = address.split(separator: "%").first.map(String.init) ?? ""
        guard !address.isEmpty else { return false }
        if let until = trusted[address], until > Date() { return true }
        trusted[address] = nil
        guard RemoteGate.allows(whois: Self.ask(["whois", "--json", address]), owner: owner) else { return false }
        trusted[address] = Date().addingTimeInterval(Self.trust)
        return true
    }

    private static func json<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    /// A setting only a check's kilod takes: one with a socket of its own (`KILO_SOCKET`).
    public static func checks(_ name: String) -> String? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["KILO_SOCKET"]?.isEmpty == false, let value = environment[name], !value.isEmpty else { return nil }
        return value
    }

    /// Runs the Tailscale command line and returns what it printed; nothing when it failed or took more than 5
    /// seconds.
    static func ask(_ arguments: [String], of tailscale: String? = tailscale) -> Data {
        guard let tailscale else { return Data() }
        // The Mac app's own binary is the command line only when told so: from Login Items it would open the
        // window instead.
        let environment = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { _, new in new }
        return Child.run(tailscale, arguments, environment: environment, within: 5).flatMap { $0.ok ? $0.output : nil } ?? Data()
    }

    /// The token, made on first use and readable by this user alone.
    private static func loadToken() -> String? {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("zyx")
        let file = folder.appendingPathComponent("remote-token")
        // A token is taken back only from a plain file of this user's, and is closed to everyone else again in
        // case a copy or a restore opened it.
        if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
           attributes[.type] as? FileAttributeType == .typeRegular,
           (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
           (try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)) != nil,
           let saved = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           saved.count >= 32 { return saved }
        // Anything else in the way is left alone, a folder above all: the remote stays off rather than delete what
        // it did not make.
        guard !FileManager.default.fileExists(atPath: file.path) else { return nil }
        // The system's generator draws from the kernel's random source on both systems.
        var generator = SystemRandomNumberGenerator()
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: file.path, contents: Data(token.utf8),
                                                 attributes: [.posixPermissions: 0o600]) else { return nil }
        } catch { return nil }
        return token
    }
}

