// The way in for a client of this host, such as kilo on a Mac: a Unix socket only this user may open. A Mac reaches
// it with `ssh -W <socket> kilo`, so sshd itself carries the connection and nothing of the client's runs here; when
// the Mac goes, sshd closes the connection and the host lets the client go. It carries no token, since ssh already
// said who it is.
#if os(Linux)
import Foundation
import Glibc
import RemoteHost
import ZyxKit

/// `accept` that marks the connection close-on-exec in the same step, so no program this host starts at that
/// moment, such as Claude Code, inherits it. Glibc has it, and keeps it from Swift.
@_silgen_name("accept4")
func accept4(_ socket: Int32, _ address: UnsafeMutablePointer<sockaddr>?, _ size: UnsafeMutablePointer<socklen_t>?,
                     _ flags: Int32) -> Int32

enum Clients {
    /// The most clients held at once; the next ones are dropped.
    static let crowd = 32
    /// The longest line a client may write: a message with pictures in it.
    static let longest = 48 * 1024 * 1024
    /// How long a client may take to say what it came for, and to read a line, in seconds.
    static let patience = (hello: 5, read: 30)

    /// The socket's path: `kilo.sock` in systemd's `RuntimeDirectory` (`/run/kilo`, which only this user may
    /// enter), `KILO_SOCKET` for a check.
    static var path: String {
        let env = ProcessInfo.processInfo.environment
        if let path = env["KILO_SOCKET"], !path.isEmpty { return path }
        let folder = env["RUNTIME_DIRECTORY"].flatMap { $0.isEmpty ? nil : $0 } ?? "/run/kilo"
        return (folder as NSString).appendingPathComponent("kilo.sock")
    }

    /// Who is at the other end of a Unix socket, as the kernel says it (`struct ucred`, which Glibc keeps from Swift).
    private struct Peer {
        var pid: pid_t = 0
        var uid: uid_t = .max
        var gid: gid_t = .max
    }

    private static let held = NSLock()
    nonisolated(unsafe) private static var live = 0

    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private static func wait(_ socket: Int32, _ option: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Writes all of `data`, and says whether it went.
    @discardableResult
    private static func write(_ socket: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = send(socket, raw.baseAddress! + sent, raw.count - sent, Int32(MSG_NOSIGNAL))
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    // MARK: The host's side

    /// Listens on the socket, on a thread of its own. The folder and the socket are closed to other users, and a
    /// caller that is another user is dropped all the same.
    @discardableResult
    static func serve() -> Bool {
        let path = path
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        // The folder itself, not what a link there points at.
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, var address = address(path) else {
            say("socket: \(folder) is not a folder of this user's alone"); return false
        }
        // A socket left by the host that ran before: nothing else is removed, and one that still answers is not.
        if lstat(path, &info) == 0 {
            let probe = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
            let live = probe >= 0 && withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            } == 0
            if probe >= 0 { close(probe) }
            guard !live else { say("socket: \(path) answers already"); return false }
            guard info.st_mode & S_IFMT == S_IFSOCK, unlink(path) == 0 else { say("socket: \(path) is in the way"); return false }
        }
        let socket = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard socket >= 0 else { say("socket: no socket"); return false }
        // Closed from the moment it exists: the mode is set by the mask, not after the bind.
        let before = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(before)
        guard bound == 0, listen(socket, 8) == 0 else { close(socket); say("socket: cannot listen on \(path)"); return false }
        say("socket: listening on \(path)")
        let deaf = Deaf("socket")
        Thread.detachNewThread {
            while true {
                let connection = accept4(socket, nil, nil, Int32(SOCK_CLOEXEC.rawValue))
                if connection < 0 {
                    if Deaf.full.contains(errno) { deaf.failed(errno); usleep(200_000); continue }
                    if [EINTR, ECONNABORTED, EAGAIN].contains(errno) { usleep(100_000); continue }
                    // The socket broke: the host stops, and systemd starts it again with a new one.
                    say("socket: stopped listening: \(String(cString: strerror(errno)))")
                    exit(1)
                }
                deaf.hears()
                var peer = Peer()
                var size = socklen_t(MemoryLayout<Peer>.size)
                held.lock()
                let room = live < crowd
                if room { live += 1 }
                held.unlock()
                guard room, getsockopt(connection, SOL_SOCKET, SO_PEERCRED, &peer, &size) == 0,
                      size == socklen_t(MemoryLayout<Peer>.size), peer.uid == getuid() else {
                    if room { held.lock(); live -= 1; held.unlock() }
                    close(connection)
                    continue
                }
                Thread.detachNewThread {
                    take(connection)
                    held.lock(); live -= 1; held.unlock()
                }
            }
        }
        return true
    }

    /// What a connection has sent, a line at a time. One reader serves a connection from its first line to its
    /// last: what came in the same read as a line waits here for the next call.
    private struct Reader {
        let connection: Int32
        private var held = [UInt8]()
        /// Where the next line starts, and how far the bytes after it were searched for its end.
        private var start = 0
        private var searched = 0

        init(_ connection: Int32) { self.connection = connection }

        /// The next line that is not empty; nil when the connection ended, timed out, or a line ran past `longest`.
        mutating func next() -> Data? {
            var piece = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                // Each byte is searched once, however many reads a long line takes.
                if let end = held[searched...].firstIndex(of: 0x0A) {
                    let line = Data(held[start..<end])
                    start = end + 1
                    searched = start
                    if !line.isEmpty { return line }
                    continue
                }
                searched = held.count
                if start > 0 {
                    held.removeFirst(start)
                    searched -= start
                    start = 0
                }
                guard held.count <= Clients.longest else { return nil }
                let n = recv(connection, &piece, piece.count, 0)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return nil }
                held.append(contentsOf: piece[0..<n])
            }
        }
    }

    /// The process at the other end of a connection, as the kernel says; 0 when unknown.
    private static func peer(_ connection: Int32) -> Int32 {
        var credentials: (pid: Int32, uid: UInt32, gid: UInt32) = (0, 0, 0)
        var size = socklen_t(MemoryLayout.size(ofValue: credentials))
        return getsockopt(connection, SOL_SOCKET, SO_PEERCRED, &credentials, &size) == 0 ? credentials.pid : 0
    }

    /// Whether the person is at the other end: sshd's session carrying the Mac's `ssh -W` (`SocketPeer.viaSSH`). For a
    /// check, `KILO_PERSON_NAME` names a process name that counts as the person too.
    private static func person(_ connection: Int32) -> Bool {
        let pid = peer(connection)
        if SocketPeer.viaSSH(pid) { return true }
        let env = ProcessInfo.processInfo.environment
        // Checks only: their kilod has a socket of its own (`KILO_SOCKET`); the service's never honors it.
        if env["KILO_SOCKET"]?.isEmpty == false, let name = env["KILO_PERSON_NAME"], !name.isEmpty { return SocketPeer.name(pid) == name }
        return false
    }

    /// Puts a form for secrets on the phone and waits for the person, or for the client to leave.
    private static func secret(_ asked: [String: Any], on connection: Int32) -> [String: Any] {
        // Linux's `struct ucred`: pid, uid, gid. Swift does not see the struct itself.
        var credentials: (pid: Int32, uid: UInt32, gid: UInt32) = (0, 0, 0)
        var size = socklen_t(MemoryLayout.size(ofValue: credentials))
        guard getsockopt(connection, SOL_SOCKET, SO_PEERCRED, &credentials, &size) == 0, credentials.pid > 0
        else { return ["error": "who asks is unknown"] }
        let fields = (asked["fields"] as? [[String: Any]] ?? []).map {
            (name: $0["name"] as? String ?? "", label: $0["label"] as? String ?? "")
        }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var kept: Headless.Kept?
        let (request, refused) = Headless.shared.askSecret(title: asked["title"] as? String ?? "", fields: fields,
                                                           caller: credentials.pid) { result in
            kept = result
            done.signal()
        }
        if let refused { return ["error": refused] }
        guard let request else { return ["error": "not asked"] }
        // The person tells the phone; the phone, after a while, the conversation. Sent at once, without its values.
        pusher.notify("想跟你要 " + (asked["title"] as? String ?? "帳密"))
        while done.wait(timeout: .now() + 1) == .timedOut {
            // The client left, or the form went another way (the conversation ended): nobody waits any more.
            var byte: UInt8 = 0
            let peeked = recv(connection, &byte, 1, Int32(MSG_PEEK | MSG_DONTWAIT))
            let gone = peeked == 0 || (peeked < 0 && errno != EAGAIN && errno != EWOULDBLOCK)
            if gone || !Headless.shared.pending(request) && kept == nil {
                if gone { Headless.shared.withdrawSecret(request) }
                // An answer may have come in that moment.
                if done.wait(timeout: .now() + 0.2) == .success { break }
                return ["error": gone ? "left" : "the form is gone"]
            }
        }
        switch kept {
        case .stored(let names): return ["stored": names]
        case .declined: return ["declined": true]
        case .failed(let name): return ["error": "could not keep " + name]
        case nil: return ["error": "not answered"]
        }
    }

    /// One client: it says what it came for on its first line, then the host answers it.
    ///
    /// - `{"watch": true}`: the tabs now, as `kilo_tabs`, and again on each change, until the client leaves.
    /// - `{"attach": "<id>"}`: the conversation of an open tab, its lines both ways, until the client leaves or the
    ///   tab closes.
    /// - `{"create": true}`, `{"open": "<id>"}`, `{"close": "<id>"}`, `{"rewind": "<id>", "at": "<record id>"}`,
    ///   `{"move": "<id>", "to": <place>}`:
    ///   one answer, `{"id": …}` or `{"ok": …}`. `create` with `"engine": "codex"` opens a Codex tab.
    /// - `{"home": true}`: the home conversation with its tab open, as a list of that one session; the phone asks
    ///   the same with `GET /home`.
    /// - `{"version": true}`: what this build is, `{"version": "<version.txt>", "commit": "<git commit>", "built":
    ///   "<UTC time>"}` (`Build`, baked in by `scripts/stamp.sh`).
    /// - `{"whoami": true}`: the conversation the caller's process runs in, by its id now: `{"id": "<id>" | null,
    ///   "home": <bool>}`.
    /// - `{"board": true}`: the task list (`RemoteBoard`, `TaskBoard.read`); the phone asks the same with `GET /board`.
    /// - `{"life": true}`: the last 7 days for the Life page (`LifeSummary`, `LifeStore.read`); the phone asks the same
    ///   with `GET /life`.
    /// - `{"history": true}`: the latest conversations with no tab, as `{"sessions": […]}`.
    /// - `{"messages": "<id>"}`: the end of a conversation, read here so only its words cross the network, as
    ///   `{"messages": […], "uuids": […]}`; `uuids` are every record in that stretch, so a live line is not shown twice.
    /// - `{"image": "<id>", "row": "<row>"}`: one picture of it, as `{"data": "<base64>"}`.
    /// - `{"notify_home": "<words>", "from": "<who>"}`: tells the home conversation something as kilod, not as the
    ///   person (the foreman's notices): `{"ok": …}`, false when it did not reach Claude Code (a question waits).
    ///   The turn it begins shows the person nothing but Kilo's texts.
    /// - `{"report": "<words>"}`: `kilo-report` from a work tab, told to home as from the tab the caller runs in:
    ///   `{"ok": …, "queued": …, "tab": "<id>" | null}`.
    /// - `{"presence": {"idle": <seconds>, "front": <bool>}}` or `{"presence": {"gone": true}}`: Kilo.app on the Mac
    ///   says whether the person is at it (`Pusher.presence`), `{"ok": …}`.
    /// - `{"focus": [FocusSpan, …]}`: Kilo.app on the Mac, the app and window the person had in front, kept in
    ///   `focus/` for `kilo-day` (`FocusStore`); only the person's own connection may send it. `{"ok": …}`.
    /// - `{"notify_home": "<head with {n}>", "from": "<who>", "gather": "<kind>", "items": ["<id>", …]}`: the same
    ///   for items of one kind (new mail). While home is busy they gather into one message with each item once,
    ///   sent when home is idle; `{"ok": true, "queued": true}` when gathered.
    /// - `{"models": true}`: each open conversation's wanted model, the one it runs now (a fallback while the
    ///   wanted one is out of credits) and its effort, and the default: `{"tabs": […], "default": {…}}`.
    /// - `{"models": {"model": "<name>", "effort": "<level>", "fallback": "<name>", "default": true}}`: puts every
    ///   open conversation on that model and effort, each key optional; `default` makes a new home conversation
    ///   start with them too, `fallback` names where a conversation goes when its model's credits run out, and
    ///   `retry` how many seconds later its next message tries the wanted model again.
    ///   `{"ok": {"<id>": true, …}}`.
    /// - `{"notify": "<words>"}`: sends the zyx app a notification as one of Kilo's messages would, to check the way
    ///   there; `{"status": <Apple's status, 0 when nothing was sent>, "apns_id": …}`.
    /// - `{"wake": true}` (or the older `{"health_wake": true}`): wakes the zyx app to take what Kilo queued for it,
    ///   the meals of `kilo-health meal` and the jobs of `kilo-agenda`, `kilo-contacts`, `kilo-photos`, `kilo-music`:
    ///   the app in front through its held `GET /wake`, otherwise Apple's background push;
    ///   `{"status": <Apple's status, 0 when nothing was sent>}`, with `"front": true` when the app in front took it.
    ///   `"background": true` (and `health_wake`) asks for the background push even for an app with the jobs
    ///   extension: the meals and motion are the app's own to do.
    /// - `{"secret": {"title": "<what for>", "fields": [{"name": "kilo/<name>", "label": "<on the phone>"}]}}`: asks
    ///   the person in the zyx app for secrets, and keeps them with `kilo-secrets`. Only a process of the home
    ///   conversation may ask: one that descends from its run, or sits in its run's cgroup (under kilo-tui). One answer when the person is done, or when the client leaves:
    ///   `{"stored": ["kilo/<name>", …]}`, `{"declined": true}` or `{"error": "<why>"}`. No value comes back.
    /// - `{"avatar": true}`: Kilo's avatar in use, `{"id", "manifest"}`, both null for the default look.
    /// - `{"avatar_set": "<folder>"}`: makes the avatar in that folder on this host (the avatar skill's, its
    ///   `manifest.json` and files) the one in use: `{"ok": true, "id": …}` or `{"ok": false, "error": "<why>"}`.
    /// - `{"avatar_file": "<name>"}`: one file of it, `{"data": "<base64>", "type": …}`, for the Mac.
    /// - `{"avatar_reset": true}`: back to the default look, `{"ok": …}`.
    private static func take(_ connection: Int32) {
        defer { close(connection) }
        wait(connection, SO_RCVTIMEO, seconds: patience.hello)
        wait(connection, SO_SNDTIMEO, seconds: patience.read)
        var reader = Reader(connection)
        guard let first = reader.next(), let hello = (try? JSONSerialization.jsonObject(with: first)) as? [String: Any]
        else { return }
        let sessions = Headless.shared
        func answer(_ object: Any) {
            write(connection, ((try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)) + Data([0x0A]))
        }
        func encoded(_ list: [RemoteSession]) -> Any {
            (try? JSONEncoder().encode(list)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        }
        if hello["history"] as? Bool == true { return answer(["sessions": encoded(sessions.history())]) }
        if hello["create"] as? Bool == true {
            // With no engine named, or Claude's, the tab is Claude Code's; the answer names any other, so a client knows
            // it was heard.
            let engine = (hello["engine"] as? String).flatMap { $0 == "claude" ? nil : $0 }
            guard engine == nil || engine == Headless.codex else { return answer(["error": "no such engine"]) }
            guard let id = sessions.create(engine: engine) else { return answer(["error": "not started"]) }
            return answer(engine.map { ["id": id, "engine": $0] } ?? ["id": id])
        }
        if hello["home"] as? Bool == true { return answer(sessions.home().map { encoded([$0]) } ?? ["error": "not started"]) }
        if hello["version"] as? Bool == true { return answer(Build.answer) }
        if hello["whoami"] as? Bool == true {
            let pid = peer(connection)
            let mine = pid > 0 ? sessions.conversation(of: pid) : nil
            return answer(["id": (mine?.id as Any?) ?? NSNull(), "home": mine?.home ?? false])
        }
        if hello["life"] as? Bool == true {
            return answer(LifeStore.read().flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? ["error": "not read"])
        }
        if hello["board"] as? Bool == true {
            return answer((try? JSONEncoder().encode(TaskBoard.read())).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:])
        }
        if let id = hello["open"] as? String { return answer(["ok": sessions.reopen(id)]) }
        if let id = hello["close"] as? String { return answer(["ok": sessions.close(id)]) }
        if let id = hello["move"] as? String, let place = hello["to"] as? Int { return answer(["ok": sessions.move(id, to: place)]) }
        if let id = hello["messages"] as? String {
            guard let file = sessions.transcript(id) else { return answer(["messages": [], "uuids": []]) }
            let data = Transcript.tail(of: file)
            let messages = (try? JSONEncoder().encode(Transcript.messages(jsonl: data, limit: 400)))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
            let uuids = Set(String(decoding: data, as: UTF8.self).matches(of: /"uuid":"([0-9a-f-]{36})"/).map { String($0.1) })
            // The id each of them was sent with, where Claude Code keeps it under another: a client finds its own by it.
            let sent = sessions.sentAs().filter { uuids.contains($0.key) }
            return answer(["messages": messages, "uuids": Array(uuids), "sent": sent])
        }
        if let id = hello["image"] as? String, let row = hello["row"] as? String {
            guard let file = sessions.transcript(id),
                  let picture = Transcript.image(jsonl: Transcript.tail(of: file, bytes: 64 * 1024 * 1024), row: row)
            else { return answer(["error": "missing"]) }
            return answer(["data": picture.data.base64EncodedString()])
        }
        if hello["avatar"] as? Bool == true {
            let avatar = (try? JSONEncoder().encode(AvatarStore.current())).flatMap { try? JSONSerialization.jsonObject(with: $0) }
            return answer(avatar ?? ["id": NSNull(), "manifest": NSNull()])
        }
        if let path = hello["avatar_set"] as? String {
            switch AvatarStore.install(from: path) {
            case .success(let id): return answer(["ok": true, "id": id])
            case .failure(let error): return answer(["ok": false, "error": error.reason])
            }
        }
        if let name = hello["avatar_file"] as? String {
            guard let (data, type) = AvatarStore.file(name) else { return answer(["error": "missing"]) }
            return answer(["data": data.base64EncodedString(), "type": type])
        }
        if hello["avatar_reset"] as? Bool == true { return answer(["ok": AvatarStore.reset()]) }
        if hello["models"] as? Bool == true { return answer(sessions.models()) }
        if let wanted = hello["models"] as? [String: Any] {
            return answer(["ok": sessions.setAll(model: wanted["model"] as? String, effort: wanted["effort"] as? String,
                                                 fallback: wanted["fallback"] as? String,
                                                 retry: (wanted["retry"] as? NSNumber)?.doubleValue,
                                                 asDefault: wanted["default"] as? Bool == true)])
        }
        if let words = hello["notify"] as? String {
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var said: [String: Any] = ["status": 0]
            pusher.notify(words) { status, id in
                said = ["status": status, "apns_id": id ?? NSNull()]
                done.signal()
            }
            _ = done.wait(timeout: .now() + 30)
            return answer(said)
        }
        if hello["health_wake"] as? Bool == true || hello["wake"] as? Bool == true {
            // The app in front holds `GET /wake` and hears the ring at once. Apple's push goes only when no app in
            // front read a queue within `PhoneBell.heard` seconds: a background push is rationed, so one spent on
            // an app in front is one missing when it is not (issue #371).
            let bell = PhoneBell.shared
            let reads = bell.readCount
            let front = bell.listening
            bell.ring()
            if front, bell.heard(after: reads) {
                say("wake: the app in front took it")
                return answer(["status": 200, "front": true])
            }
            // Meals and motion are the app's own work, which the extension does not do: a background push for them.
            let quiet = hello["health_wake"] as? Bool == true || hello["background"] as? Bool == true
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var said = 0
            pusher.wake(visible: !quiet) { status in
                said = status
                done.signal()
            }
            _ = done.wait(timeout: .now() + 30)
            return answer(["status": said])
        }
        // A tab is named by kilod, whatever it calls itself; a program of no tab (the triggers) names itself.
        let caller = peer(connection)
        let callerTab = caller > 0 ? sessions.tab(of: caller) : nil
        let tabName = callerTab.map { "分頁 \($0.name.prefix(24))(id \($0.id))" }
        if let words = hello["notify_home"] as? String, let key = hello["gather"] as? String,
           let items = hello["items"] as? [String] {
            // A tab gathers under a key of its own: it cannot join, or rename, what a trigger gathered.
            switch sessions.notifyHome(words, from: tabName ?? hello["from"] as? String ?? "kilod",
                                       gather: callerTab.map { "\(key)@\($0.id)" } ?? key, items: items) {
            case .sent: return answer(["ok": true])
            case .queued: return answer(["ok": true, "queued": true])
            case .failed: return answer(["ok": false])
            }
        }
        if let report = hello["presence"] as? [String: Any] {
            // Kilo.app on the Mac: whether the person is at it, so a message of home's is not pushed to the iPhone too.
            if report["gone"] as? Bool == true { pusher.presence(nil); return answer(["ok": true]) }
            guard let idle = (report["idle"] as? NSNumber)?.doubleValue, idle >= 0 else { return answer(["ok": false]) }
            pusher.presence(MacPresence(idle: idle, front: report["front"] as? Bool == true, at: Date()))
            return answer(["ok": true])
        }
        if let raw = hello["focus"] {
            // Kilo.app on the Mac: what was in front. Titles are the person's reading, so a program here cannot add to
            // them, and only a count is logged.
            guard person(connection) else { return answer(["ok": false, "error": "only the person's Mac"]) }
            guard let data = try? JSONSerialization.data(withJSONObject: raw),
                  let spans = try? JSONDecoder().decode([FocusSpan].self, from: data), FocusSpan.valid(spans)
            else { return answer(["ok": false, "error": "1 to \(FocusSpan.most) valid spans"]) }
            let taken = FocusStore.take(spans)
            say("focus: \(spans.count), \(taken ? "kept" : "NOT kept")")
            return answer(["ok": taken])
        }
        if let words = hello["report"] as? String {
            // `kilo-report` from a work tab: home hears it named by the tab the caller runs in, as the kernel says.
            let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 4000 else { return answer(["ok": false, "error": "1 to 4000 characters"]) }
            let pid = peer(connection)
            let tab = pid > 0 ? sessions.tab(of: pid) : nil
            let from = tab.map { "分頁 \($0.name.prefix(24))(id \($0.id))" } ?? "kilo-report(不屬於任何分頁的程式)"
            say("report: \(tab.map { "tab=\($0.id)" } ?? "no tab") to home")
            switch sessions.notifyHome(trimmed, from: from) {
            case .sent: return answer(["ok": true, "tab": (tab?.id as Any?) ?? NSNull()])
            case .queued: return answer(["ok": true, "queued": true, "tab": (tab?.id as Any?) ?? NSNull()])
            case .failed: return answer(["ok": false])
            }
        }
        if let words = hello["notify_home"] as? String {
            // Held for later is taken too: home hears it once nothing waits on the person there. A tab is named by
            // kilod, whatever it calls itself.
            let from = tabName ?? hello["from"] as? String ?? "kilod"
            switch sessions.notifyHome(words, from: from) {
            case .sent: return answer(["ok": true])
            case .queued: return answer(["ok": true, "queued": true])
            case .failed: return answer(["ok": false])
            }
        }
        // The question a conversation waits on, and its answer: the same as the phone's `GET /screen` and
        // `POST /answer`, for a check on this machine.
        if let id = hello["screen"] as? String {
            return answer(sessions.screen(id).flatMap { try? JSONEncoder().encode($0) }
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? ["error": "missing"])
        }
        if let id = hello["answer"] as? String {
            // An answer to the person's question is the person's: a program here gives none (an attached one cannot
            // either, `Headless.heard`).
            guard person(connection) else {
                say("answer tab=\(id) refused: \(sessions.sender(of: peer(connection))) is not the person")
                return answer(["ok": false])
            }
            guard let seen = hello["seen"] as? String, let words = hello["answers"] as? [String] else { return answer(["ok": false]) }
            return answer(["ok": sessions.answer(RemoteAnswer(seen: seen, answers: words), in: id)])
        }
        if let id = hello["press"] as? String {
            // Declining a form is the person's too: the Mac's Skip on a form for secrets comes this way.
            guard person(connection) else {
                say("press tab=\(id) refused: \(sessions.sender(of: peer(connection))) is not the person")
                return answer(["ok": false])
            }
            guard let key = (hello["key"] as? String).flatMap(RemoteKey.init(rawValue:)) else { return answer(["ok": false]) }
            return answer(["ok": sessions.press(RemotePress(key: key, seen: hello["seen"] as? String, dialog: true), in: id)])
        }
        if let asked = hello["secret"] as? [String: Any] { return answer(secret(asked, on: connection)) }
        if let id = hello["rewind"] as? String { return answer(["ok": sessions.rewind(id, to: hello["at"] as? String ?? "")]) }
        let out: @Sendable (Data) -> Bool = { write(connection, $0) }
        let shut: @Sendable () -> Void = { shutdown(connection, Int32(SHUT_RDWR)) }
        let client: Headless.Client
        if hello["watch"] as? Bool == true {
            client = sessions.watch(out: out, shut: shut)
        } else if let id = hello["attach"] as? String,
                  let attached = sessions.attach(id, out: out, shut: shut, sender: person(connection) ? nil : sessions.sender(of: peer(connection))) {
            client = attached
        } else {
            return answer(["type": "zyx_detached", "reason": "missing"])
        }
        // Followed for as long as it takes.
        wait(connection, SO_RCVTIMEO, seconds: 0)
        // What a client wrote before it was let go is not taken after. A watcher has nothing to say: its lines are
        // read only to learn when it leaves.
        while !client.left, let line = reader.next() {
            if !client.session.isEmpty { sessions.heard(line, from: client) }
        }
        // The client left, or was let go: the conversation goes on without it.
        sessions.detach(client)
        client.drain()
    }
}
#endif
