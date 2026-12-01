import Foundation
import Network
import os
import Security
import ZyxKit

/// The phone's remote: lists the Claude Code sessions, reads one's
/// conversation, types a message into its tmux pane, opens a new one.
///
/// Whoever reaches this can type into sessions that run commands, so it is
/// a remote shell and is guarded as one:
/// - It listens on the Mac's tailnet address only, never on the LAN or loopback,
///   and drops a connection that came in through any other interface.
/// - Each caller's address must be the owner's own phone or tablet, as
///   Tailscale itself says (`tailscale whois`): the same user, not a tagged
///   machine, running iOS.
/// - Each request carries the token in `~/Library/Application Support/zyx/remote-token`.
/// - A request names a session by its id. The pane and the transcript come
///   from the running sessions here, never from the request.
final class Remote: @unchecked Sendable {
    static let port: NWEndpoint.Port = 9878
    private static let tailscale = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale",
                                    "/usr/local/bin/tailscale"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    /// How long a caller's address stays trusted before Tailscale is asked again.
    private static let trust: TimeInterval = 300
    /// The most connections held at once; the next ones are dropped.
    private static let crowd = 16

    private let queue = DispatchQueue(label: "tw.zyx.remote")
    /// Reads pictures, one at a time, off the server's queue.
    private let pictures = DispatchQueue(label: "tw.zyx.remote.pictures", qos: .userInitiated)
    /// Reads the account, one at a time, beside the pictures: a slow read holds up no picture, and a second request
    /// waits for the first and takes what it read.
    private let accounts = DispatchQueue(label: "tw.zyx.remote.account", qos: .userInitiated)
    /// Who was let in and who was not, in the system log: `log show --predicate 'subsystem == "tw.zyx.app"'`.
    private let log = Logger(subsystem: "tw.zyx.app", category: "remote")
    private var listener: NWListener?
    private var owner: Int64 = 0
    private var trusted: [String: Date] = [:]
    private var token = ""
    /// The tailnet's interface, like `utun1`.
    private var interface = ""
    /// The connections held now.
    private var live: Set<ObjectIdentifier> = []
    /// The connections let to send a long body: the owner's, checked from the head alone.
    private var long: Set<ObjectIdentifier> = []
    /// The names the Mac gave to uploads, each with the file it wrote: only these may ride a
    /// message, and only while the file there is still that file. Kept on disk, so an upload
    /// taken before a restart still rides a message after it.
    private var issued: [String: Written] = [:]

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

    /// What `decide` answers: at once, or, for work too long for the server's one queue, later.
    private enum Answer {
        case now(Int, Data)
        case later(@Sendable () -> (Int, Data, String))
        /// Later, on the account's own queue.
        case account(@Sendable () -> (Int, Data, String))
    }
    /// Takes the phone's Live Activity tokens.
    private let pusher: Pusher

    init(pusher: Pusher) {
        self.pusher = pusher
    }

    func start() {
        // tmux may leave before it reads a message: that is an error to
        // report, not a signal that ends zyx.
        signal(SIGPIPE, SIG_IGN)
        queue.async {
            self.issued = Self.loadIssued()
            self.open()
        }
    }

    /// Listens once Tailscale is up; tries again each minute until then.
    private func open() {
        guard listener == nil else { return }
        guard let home = RemoteGate.home(status: Self.ask(["status", "--json"])), let token = Self.loadToken(),
              let interface = Self.interface(holding: home.address) else {
            queue.asyncAfter(deadline: .now() + 60) { self.open() }
            return
        }
        // Whoever was trusted under the last sign-in is asked about again.
        trusted.removeAll()
        owner = home.owner
        self.token = token
        self.interface = interface
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(home.address), port: Self.port)
        guard let listener = try? NWListener(using: parameters) else {
            queue.asyncAfter(deadline: .now() + 60) { self.open() }
            return
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, case .failed = state else { return }
            // The tailnet address went away: start over when it is back.
            self.listener?.cancel()
            self.listener = nil
            self.queue.asyncAfter(deadline: .now() + 60) { self.open() }
        }
        self.listener = listener
        listener.start(queue: queue)
        log.notice("listening on \(home.address, privacy: .public) through \(interface, privacy: .public)")
    }

    private func accept(_ connection: NWConnection) {
        guard live.count < Self.crowd else { return connection.cancel() }
        let id = ObjectIdentifier(connection)
        live.insert(id)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                // The address alone does not say which way the packets came:
                // only the tailnet's own interface is taken.
                let came = connection.currentPath?.availableInterfaces.first?.name ?? "none"
                guard came == self.interface else {
                    self.log.notice("dropped: came through \(came, privacy: .public)")
                    return connection.cancel()
                }
                self.read(connection)
            case .failed: connection.cancel()
            case .cancelled:
                self.live.remove(id)
                self.long.remove(id)
            default: break
            }
        }
        connection.start(queue: queue)
        // A typed request is whole within seconds; only an upload the gate let in gets longer.
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            if self?.long.contains(id) != true { connection.cancel() }
        }
        queue.asyncAfter(deadline: .now() + 60) { connection.cancel() }
    }

    /// What a connection has sent so far, kept in one place and added to
    /// in place, so a long body is not copied again with every piece.
    /// Touched on the server's one queue only.
    private final class Inbox: @unchecked Sendable {
        var data = Data()
    }

    private func read(_ connection: NWConnection, into inbox: Inbox = Inbox(), until need: Int? = nil) {
        // Never more than the body still owed, once its length is known.
        let most = need.map { max(1, min(1 << 20, $0 - inbox.data.count)) } ?? RemoteRequest.limit
        connection.receive(minimumIncompleteLength: 1, maximumLength: most) { [weak self] data, _, done, error in
            guard let self, error == nil else { return connection.cancel() }
            if let data { inbox.data.append(data) }
            // A long body is waited for, not read again with every piece of it.
            if let need, inbox.data.count < need {
                return done ? connection.cancel() : self.read(connection, into: inbox, until: need)
            }
            switch RemoteRequest.read(inbox.data) {
            case .request(let request):
                let answer = self.decide(request, from: connection.endpoint)
                switch answer {
                case .now(let code, let body):
                    // An answer the gate let out gets the longer time to leave.
                    if code == 200 { self.long.insert(ObjectIdentifier(connection)) }
                    self.reply(connection, code, body)
                case .later(let work), .account(let work):
                    // Let in already: a picture may take longer than a typed request.
                    self.long.insert(ObjectIdentifier(connection))
                    // One picture at a time: each read may hold 64 MB.
                    let lane: DispatchQueue
                    if case .account = answer { lane = self.accounts } else { lane = self.pictures }
                    lane.async {
                        let (code, body, type) = work()
                        self.queue.async { self.reply(connection, code, body, type) }
                    }
                }
            case .bad: self.reply(connection, 400, Data())
            case .more:
                guard !done else { return connection.cancel() }
                let need = RemoteRequest.total(of: inbox.data)
                let id = ObjectIdentifier(connection)
                // A long body is taken only from who may send it, asked before it comes.
                if let need, need > RemoteRequest.limit + RemoteRequest.headLimit, !self.long.contains(id) {
                    guard let head = RemoteRequest.head(of: inbox.data), RemoteGate.holds(self.token, headers: head.headers),
                          self.mayAsk(connection.endpoint) else { return self.reply(connection, 403, Data()) }
                    self.long.insert(id)
                    inbox.data.reserveCapacity(need)
                }
                self.read(connection, into: inbox, until: need)
            }
        }
    }

    private func reply(_ connection: NWConnection, _ code: Int, _ body: Data, _ type: String = "application/json") {
        let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        // The final message closes our side once the bytes are out; the
        // timers in `accept` cancel what is left.
        connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [queue] _ in
                            // A moment for the bytes to leave, then the slot is free again.
                            queue.asyncAfter(deadline: .now() + 1) { connection.cancel() }
                        })
    }

    private func decide(_ request: RemoteRequest, from endpoint: NWEndpoint) -> Answer {
        // A picture is read from up to 64 MB of transcript: off the server's one queue, so the
        // other requests do not wait behind it. The gate and the session are checked here first.
        if case .image(let id, let row)? = RemoteRoute(method: request.method, path: request.path),
           RemoteGate.holds(token, headers: request.headers) {
            guard mayAsk(endpoint) else {
                log.notice("refused: \(String(describing: endpoint), privacy: .public) is not the owner's iOS device")
                return .now(403, Data())
            }
            guard let agent = session(id), let file = Transcript.file(session: agent.id) else { return .now(404, Data()) }
            return .later {
                // A picture says its own type, taken from a fixed list.
                guard let picture = Transcript.image(jsonl: Transcript.tail(of: file, bytes: 64 * 1024 * 1024), row: row)
                else { return (404, Data(), "application/json") }
                return (200, picture.data, picture.type)
            }
        }
        // The account is read from a `claude -p` that takes a few seconds: off the server's one queue too.
        if case .account? = RemoteRoute(method: request.method, path: request.path), RemoteGate.holds(token, headers: request.headers) {
            guard mayAsk(endpoint) else {
                log.notice("refused: \(String(describing: endpoint), privacy: .public) is not the owner's iOS device")
                return .now(403, Data())
            }
            return .account {
                guard let account = Account.read() else { return (503, Data(), "application/json") }
                return (200, Self.json(account), "application/json")
            }
        }
        let (code, body) = decided(request, from: endpoint)
        return .now(code, body)
    }

    private func decided(_ request: RemoteRequest, from endpoint: NWEndpoint) -> (Int, Data) {
        // The token first: without it nobody makes this Mac ask Tailscale anything.
        guard RemoteGate.holds(token, headers: request.headers) else {
            log.notice("refused: no token from \(String(describing: endpoint), privacy: .public)")
            return (403, Data())
        }
        guard mayAsk(endpoint) else {
            log.notice("refused: \(String(describing: endpoint), privacy: .public) is not the owner's iOS device")
            return (403, Data())
        }
        guard let route = RemoteRoute(method: request.method, path: request.path) else { return (404, Data()) }
        switch route {
        case .commands:
            return (200, Self.json(Commands.list()))
        case .list:
            return (200, Self.json(sessions().map(RemoteSession.init)))
        case .create:
            return (Terminal.newSession(front: false) ? 200 : 503, Data("{}".utf8))
        case .push:
            guard let tokens = try? JSONDecoder().decode(RemotePushTokens.self, from: request.body), tokens.valid
            else { return (400, Data()) }
            return pusher.register(tokens) ? (200, Data("{}".utf8)) : (503, Data())
        case .history(let id):
            // Only a running session's conversation: the id is looked up
            // among them before any file is opened.
            guard let agent = session(id), let file = Transcript.file(session: agent.id) else { return (404, Data()) }
            var history = Transcript.history(jsonl: Transcript.tail(of: file))
            history.session = RemoteSession(agent)
            return (200, Self.json(history))
        case .image, .account:
            // `decide` answers it, once the gate let it in; here only a refused one arrives.
            return (404, Data())
        case .upload(let id):
            guard session(id) != nil else { return (404, Data()) }
            guard let ending = RemoteGate.upload(type: request.headers["content-type"], body: request.body),
                  let name = keep(request.body, ending: ending) else { return (400, Data()) }
            return (200, Self.json(RemoteFile(name: name)))
        case .screen(let id):
            guard let agent = session(id), let pane = agent.pane, Terminal.holds(pane: pane, pid: agent.pid),
                  let captured = Terminal.screen(of: pane) else { return (404, Data()) }
            return (200, Self.json(RemotePane(captured: captured, waiting: agent.status.isWaiting)))
        case .press(let id):
            guard let press = try? JSONDecoder().decode(RemotePress.self, from: request.body) else { return (400, Data()) }
            // The program in front is read before the pane is checked, so it is this session's:
            // the key then goes only while that program is still in front.
            guard let agent = session(id), let pane = agent.pane, let program = Terminal.program(in: pane, of: agent.pid),
                  Terminal.holds(pane: pane, pid: agent.pid)
            else { return (404, Data()) }
            // tmux's copy mode would take the key for itself.
            guard Terminal.takesKeys(pane) else {
                // Escape leaves the mode, so the phone is not stuck behind it; any other key waits.
                if press.key == .escape { _ = Terminal.call(Notice.leaveMode(of: pane)) }
                return (409, Data())
            }
            // A digit picks a choice, so it goes only to a session that waits on a dialog;
            // anywhere else it would be typed into the next message.
            if press.key.picks && !agent.status.isWaiting { return (409, Data()) }
            // A key that can agree is pressed only at the screen the person saw, whatever the
            // session's file says of it: another dialog may have taken the place of the one shown.
            // Escape counts while a dialog is up, since it answers no to it.
            if press.key.confirms || agent.status.isWaiting {
                guard let shown = Terminal.screen(of: pane), press.seen == RemotePane.mark(of: shown) else { return (409, Data()) }
            }
            return (Terminal.press(press.key, in: pane, running: program) ? 200 : 409, Data("{}".utf8))
        case .send(let id):
            guard let sent = try? JSONDecoder().decode(RemoteSend.self, from: request.body) else { return (400, Data()) }
            // The files are named by the Mac's own names, and found in its own folder.
            let names = sent.files ?? []
            guard names.count <= RemoteGate.mostFiles, let files = kept(names) else { return (400, Data()) }
            let words = sent.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let text = words.isEmpty && !files.isEmpty ? "" : RemoteGate.message(sent.text) else { return (400, Data()) }
            // The pane must still run this very session, checked right before typing.
            guard let agent = session(id), let pane = agent.pane, Terminal.holds(pane: pane, pid: agent.pid)
            else { return (404, Data()) }
            // A session that waits on a dialog would take the words as its answer.
            guard !agent.status.isWaiting, Terminal.takesKeys(pane) else { return (409, Data()) }
            // Before every step: still this session in front, taking keys, with no dialog up.
            let typed = Terminal.say(text, files: files, to: pane, of: agent.pid) {
                Terminal.holds(pane: pane, pid: agent.pid) && Terminal.takesKeys(pane)
                    && self.session(id)?.status.isWaiting == false
            }
            switch typed {
            case .sent: return (200, Data("{}".utf8))
            case .refused: return (409, Data("{}".utf8))
            // Some of it is in the input: the phone must not send it again, so it says so.
            case .partial(let files, let words): return (409, Self.json(RemotePartial(files: files, words: words)))
            }
        }
    }

    /// Where uploads wait: a folder of this user's alone, with no space in its path.
    private static let uploads = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("zyx/remote-uploads")

    /// The uploads folder, made if missing, or nil when what is there is
    /// not a plain folder of this user's.
    private static func uploadsFolder() -> URL? {
        try? FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(uploads.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { return nil }
        chmod(uploads.path, 0o700)
        return uploads
    }

    /// Writes an upload under a name of the Mac's own choosing and returns
    /// the name. Uploads older than a week, and all but the newest 200, go.
    private func keep(_ body: Data, ending: String) -> String? {
        guard let folder = Self.uploadsFolder() else { return nil }
        let manager = FileManager.default
        let old = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let dated = old.filter { RemoteGate.isUpload($0.lastPathComponent) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (index, entry) in dated.enumerated() where index >= 200 || entry.1 < Date().addingTimeInterval(-7 * 86400) {
            let name = entry.0.lastPathComponent
            // Only a file this Mac wrote and gave a name to, while it is still that file: a plain
            // file, since `unlink` takes no folder and follows no link. Anything else stays.
            var info = stat()
            if let written = issued[name], lstat(entry.0.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
               Written(info) == written {
                unlink(entry.0.path)
                issued[name] = nil
            }
        }
        Self.saveIssued(issued)
        let name = "\(UUID().uuidString.lowercased()).\(ending)"
        // A new file only: never through a link, never over what is there.
        let descriptor = Darwin.open(folder.appendingPathComponent(name).path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard (try? handle.write(contentsOf: body)) != nil, fstat(descriptor, &info) == 0 else {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
            return nil
        }
        issued[name] = Written(info)
        // A name the Mac could not keep on disk would not survive a restart: it is not given out.
        guard Self.saveIssued(issued) else {
            issued[name] = nil
            unlink(folder.appendingPathComponent(name).path)
            return nil
        }
        return name
    }

    /// The paths of the uploads `names` name, or nil when one is not an upload this Mac gave
    /// that name to, or the file there is no longer the one it wrote.
    private func kept(_ names: [String]) -> [String]? {
        guard !names.isEmpty else { return [] }
        guard let folder = Self.uploadsFolder() else { return nil }
        var paths: [String] = []
        for name in names {
            let path = folder.appendingPathComponent(name).path
            var info = stat()
            guard RemoteGate.isUpload(name), let written = issued[name], lstat(path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, Written(info) == written else { return nil }
            paths.append(path)
        }
        return paths
    }

    /// The names given out, kept next to the uploads. Its name is no upload's, so pruning skips it.
    private static var issuedFile: URL { uploads.appendingPathComponent("issued.json") }

    /// The names given out before, each only while its file is still the one written.
    private static func loadIssued() -> [String: Written] {
        guard let folder = uploadsFolder() else { return [:] }
        let descriptor = Darwin.open(issuedFile.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        // No list yet: the uploads there are an older zyx's. None of them rides a message.
        guard descriptor >= 0 else {
            if errno == ENOENT { migrate(folder) }
            return [:]
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size <= 1 << 20, let data = try? handle.read(upToCount: 1 << 20),
              let saved = try? JSONDecoder().decode([String: Written].self, from: data) else { return [:] }
        return saved.filter { name, written in
            var now = stat()
            return RemoteGate.isUpload(name) && lstat(folder.appendingPathComponent(name).path, &now) == 0
                && now.st_mode & S_IFMT == S_IFREG && Written(now) == written
        }
    }

    /// Once, when an older zyx left uploads and no list: an empty list starts. The files there
    /// stay as they are: none of them rides a message, and none is deleted, since nothing says
    /// which ones that older zyx wrote.
    private static func migrate(_ folder: URL) {
        saveIssued([:])
    }

    /// Written to a new file closed to everyone else, then renamed over the old one.
    @discardableResult
    private static func saveIssued(_ issued: [String: Written]) -> Bool {
        guard let folder = uploadsFolder(), let data = try? JSONEncoder().encode(issued) else { return false }
        let temporary = folder.appendingPathComponent("issued.json.new")
        unlink(temporary.path)
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard (try? handle.write(contentsOf: data)) != nil, rename(temporary.path, issuedFile.path) == 0 else {
            unlink(temporary.path)
            return false
        }
        return true
    }

    /// The running sessions, named by their tmux tab titles as on the island.
    private func sessions() -> [Agent] {
        let titles = Terminal.titles()
        return Agent.load().map { agent in
            var agent = agent
            if let title = agent.pane.flatMap({ titles[$0] }), !title.isEmpty { agent.name = title }
            return agent
        }
    }

    private func session(_ id: String) -> Agent? {
        Agent.load().first { $0.id.lowercased() == id.lowercased() }
    }

    /// Whether the caller is one of the owner's own devices on the tailnet.
    private func mayAsk(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        let address = "\(host)".split(separator: "%").first.map(String.init) ?? ""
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

    /// Runs the Tailscale command line and returns what it printed; nothing
    /// when it failed or took more than 5 seconds.
    private static func ask(_ arguments: [String]) -> Data {
        guard let tailscale else { return Data() }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: tailscale)
        process.arguments = arguments
        // The app's own binary is the command line only when told so: from
        // Login Items it would open the window instead.
        process.environment = (ProcessInfo.processInfo.environment).merging(["TAILSCALE_BE_CLI": "1"]) { _, new in new }
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return Data() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : Data()
    }

    /// The name of the interface that holds `address`, like `utun1`.
    private static func interface(holding address: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var entry = list
        while let current = entry {
            defer { entry = current.pointee.ifa_next }
            guard let raw = current.pointee.ifa_addr, raw.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(raw, socklen_t(raw.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let bytes = host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            if String(decoding: bytes, as: UTF8.self) == address { return String(cString: current.pointee.ifa_name) }
        }
        return nil
    }

    /// The token, made on first use and readable by this user alone.
    private static func loadToken() -> String? {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("zyx")
        let file = folder.appendingPathComponent("remote-token")
        // A token is taken back only from a plain file of this user's, and is
        // closed to everyone else again in case a copy or a restore opened it.
        if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
           attributes[.type] as? FileAttributeType == .typeRegular,
           (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
           (try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)) != nil,
           let saved = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           saved.count >= 32 { return saved }
        // Anything else in the way is left alone, a folder above all: the
        // remote stays off rather than delete what it did not make.
        guard !FileManager.default.fileExists(atPath: file.path) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: file.path, contents: Data(token.utf8),
                                                 attributes: [.posixPermissions: 0o600]) else { return nil }
        } catch { return nil }
        return token
    }
}

extension RemoteSession {
    init(_ agent: Agent) {
        self.init(id: agent.id, name: agent.name, status: agent.status.label,
                  working: agent.status == .working, waiting: agent.status.isWaiting, since: agent.since)
    }
}
