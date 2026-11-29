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
    /// The type of the picture being answered with, between `decide` and `answer`.
    private var pictureType: String?

    func start() {
        // tmux may leave before it reads a message: that is an error to
        // report, not a signal that ends zyx.
        signal(SIGPIPE, SIG_IGN)
        queue.async { self.open() }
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
                self.read(connection, so: Data())
            case .failed: connection.cancel()
            case .cancelled: self.live.remove(id)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { connection.cancel() }
    }

    private func read(_ connection: NWConnection, so far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: RemoteRequest.limit) { [weak self] data, _, done, error in
            guard let self, error == nil else { return connection.cancel() }
            let all = far + (data ?? Data())
            switch RemoteRequest.read(all) {
            case .request(let request):
                let (code, body, type) = self.answer(request, from: connection.endpoint)
                self.reply(connection, code, body, type)
            case .bad: self.reply(connection, 400, Data())
            case .more: done ? connection.cancel() : self.read(connection, so: all)
            }
        }
    }

    private func reply(_ connection: NWConnection, _ code: Int, _ body: Data, _ type: String = "application/json") {
        let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        // The final message closes our side once the bytes are out; the
        // 15 second timer in `accept` cancels what is left.
        connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [queue] _ in
                            // A moment for the bytes to leave, then the slot is free again.
                            queue.asyncAfter(deadline: .now() + 1) { connection.cancel() }
                        })
    }

    private func answer(_ request: RemoteRequest, from endpoint: NWEndpoint) -> (Int, Data, String) {
        let (code, body) = decide(request, from: endpoint)
        // A picture says its own type, taken from a fixed list; the rest is JSON.
        if code == 200, case .image? = RemoteRoute(method: request.method, path: request.path),
           let type = pictureType { return (code, body, type) }
        return (code, body, "application/json")
    }

    private func decide(_ request: RemoteRequest, from endpoint: NWEndpoint) -> (Int, Data) {
        pictureType = nil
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
        case .list:
            return (200, Self.json(sessions().map(RemoteSession.init)))
        case .create:
            return (Terminal.newSession(front: false) ? 200 : 503, Data("{}".utf8))
        case .history(let id):
            // Only a running session's conversation: the id is looked up
            // among them before any file is opened.
            guard let agent = session(id), let file = Transcript.file(session: agent.id) else { return (404, Data()) }
            return (200, Self.json(RemoteHistory(messages: Transcript.messages(jsonl: Transcript.tail(of: file)))))
        case .image(let id, let row):
            // As with the history: a running session's own transcript, and the row decides the rest.
            guard let agent = session(id), let file = Transcript.file(session: agent.id),
                  let picture = Transcript.image(jsonl: Transcript.tail(of: file, bytes: 64 * 1024 * 1024), row: row)
            else { return (404, Data()) }
            pictureType = picture.type
            return (200, picture.data)
        case .send(let id):
            guard let text = (try? JSONDecoder().decode(RemoteSend.self, from: request.body)).flatMap({ RemoteGate.message($0.text) })
            else { return (400, Data()) }
            // The pane must still run this very session, checked right before typing.
            guard let agent = session(id), let pane = agent.pane, Terminal.holds(pane: pane, pid: agent.pid)
            else { return (404, Data()) }
            // A session that waits on a dialog would take the words as its answer.
            guard !agent.status.isWaiting else { return (409, Data()) }
            return (Terminal.say(text, to: pane) ? 200 : 502, Data("{}".utf8))
        }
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
