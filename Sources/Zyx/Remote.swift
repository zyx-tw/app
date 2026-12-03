import Foundation
import Network
import os
import RemoteHost
import ZyxKit

/// The Mac's listener for the phone's remote: Network on the tailnet address, through the tailnet's own
/// interface. What each request may do is `RemoteServer`'s, shared with the Linux host's listener.
final class Remote: @unchecked Sendable {
    static let port = NWEndpoint.Port(rawValue: RemoteServer.port)!
    /// The most connections held at once; the next ones are dropped.
    private static let crowd = 16

    private let queue = DispatchQueue(label: "tw.zyx.remote")
    /// Reads pictures, one at a time, off the server's queue.
    private let pictures = DispatchQueue(label: "tw.zyx.remote.pictures", qos: .userInitiated)
    /// Reads the account, one at a time, beside the pictures: a slow read holds up no picture, and a second request
    /// waits for the first and takes what it read.
    private let accounts = DispatchQueue(label: "tw.zyx.remote.account", qos: .userInitiated)
    /// Who was let in and who was not, in the system log: `log show --predicate 'subsystem == "tw.zyx.app"'`.
    private static let log = Logger(subsystem: "tw.zyx.app", category: "remote")
    private var listener: NWListener?
    /// The tailnet's interface, like `utun1`.
    private var interface = ""
    /// The connections held now.
    private var live: Set<ObjectIdentifier> = []
    /// The connections let to send a long body: the owner's, checked from the head alone.
    private var long: Set<ObjectIdentifier> = []
    private let server: RemoteServer

    init(pusher: Pusher) {
        server = RemoteServer(register: { pusher.register($0) }, log: { Remote.log.notice("\($0, privacy: .public)") })
    }

    func start() {
        // tmux may leave before it reads a message: that is an error to
        // report, not a signal that ends zyx.
        signal(SIGPIPE, SIG_IGN)
        queue.async { self.open() }
    }

    /// Listens once Tailscale is up; tries again each minute until then.
    private func open() {
        guard listener == nil else { return }
        guard let address = server.prepare(), let interface = Self.interface(holding: address) else {
            queue.asyncAfter(deadline: .now() + 60) { self.open() }
            return
        }
        self.interface = interface
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: Self.port)
        guard let listener = try? NWListener(using: parameters) else {
            queue.asyncAfter(deadline: .now() + 60) { self.open() }
            return
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                Self.log.notice("listening on \(address, privacy: .public) through \(interface, privacy: .public)")
            case .failed(let error), .waiting(let error):
                let held: Bool = if case .waiting = state { true } else { false }
                // The tailnet address went away, or the port is still held (by the zyx this one
                // replaced, while it quits): a waiting listener never tries again on its own.
                Self.log.notice("not listening: \(error.localizedDescription, privacy: .public)")
                guard self.listener === listener else { return }
                listener.cancel()
                self.listener = nil
                // A held port frees within seconds; a lost address takes longer.
                self.queue.asyncAfter(deadline: .now() + (held ? 5 : 60)) { self.open() }
            default:
                break
            }
        }
        self.listener = listener
        listener.start(queue: queue)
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
                    Self.log.notice("dropped: came through \(came, privacy: .public)")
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
                let answer = self.server.decide(request, from: Self.address(of: connection.endpoint))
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
                    guard let head = RemoteRequest.head(of: inbox.data),
                          self.server.mayStream(head, from: Self.address(of: connection.endpoint))
                    else { return self.reply(connection, 403, Data()) }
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

    /// The caller's address as text, without a zone; empty for anything but an address and port.
    private static func address(of endpoint: NWEndpoint) -> String {
        guard case .hostPort(let host, _) = endpoint else { return "" }
        return "\(host)".split(separator: "%").first.map(String.init) ?? ""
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
}
