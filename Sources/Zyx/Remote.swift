import Foundation
import Network
import Security
import ZyxKit

/// The phone's remote: lists the Claude Code sessions, reads one's
/// conversation, types a message into its tmux pane, opens a new one.
///
/// Whoever reaches this can type into sessions that run commands, so it is
/// a remote shell and is guarded as one:
/// - It listens on the Mac's tailnet address only, never on the LAN or loopback.
/// - Each caller's address must be one of the owner's own devices, as
///   Tailscale itself says (`tailscale whois`): the same user, not a tagged machine.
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
    private static let longest = 16_000

    private let queue = DispatchQueue(label: "tw.zyx.remote")
    private var listener: NWListener?
    private var owner: Int64 = 0
    private var trusted: [String: Date] = [:]
    private var token = ""

    func start() {
        queue.async { self.open() }
    }

    /// Listens once Tailscale is up; tries again each minute until then.
    private func open() {
        guard listener == nil else { return }
        guard let home = RemoteGate.home(status: Self.ask(["status", "--json"])), let token = Self.loadToken() else {
            queue.asyncAfter(deadline: .now() + 60) { self.open() }
            return
        }
        owner = home.owner
        self.token = token
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(home.address), port: Self.port)
        parameters.allowLocalEndpointReuse = true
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
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { connection.cancel() }
        read(connection, so: Data())
    }

    private func read(_ connection: NWConnection, so far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: RemoteRequest.limit) { [weak self] data, _, done, error in
            guard let self, error == nil else { return connection.cancel() }
            let all = far + (data ?? Data())
            switch RemoteRequest.read(all) {
            case .request(let request):
                let (code, body) = self.answer(request, from: connection.endpoint)
                self.reply(connection, code, body)
            case .bad: self.reply(connection, 400, Data())
            case .more: done ? connection.cancel() : self.read(connection, so: all)
            }
        }
    }

    private func reply(_ connection: NWConnection, _ code: Int, _ body: Data) {
        let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func answer(_ request: RemoteRequest, from endpoint: NWEndpoint) -> (Int, Data) {
        guard mayAsk(endpoint), RemoteGate.holds(token, headers: request.headers) else { return (403, Data()) }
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
        case .send(let id):
            guard let pane = session(id)?.pane else { return (404, Data()) }
            guard let text = (try? JSONDecoder().decode(RemoteSend.self, from: request.body))?.text
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= Self.longest
            else { return (400, Data()) }
            Terminal.say(text, to: pane)
            return (200, Data("{}".utf8))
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

    /// Runs the Tailscale command line and returns what it printed.
    private static func ask(_ arguments: [String]) -> Data {
        guard let tailscale else { return Data() }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: tailscale)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return Data() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    /// The token, made on first use and readable by this user alone.
    private static func loadToken() -> String? {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("zyx")
        let file = folder.appendingPathComponent("remote-token")
        if let saved = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           saved.count >= 32 { return saved }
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
