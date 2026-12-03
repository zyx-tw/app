import Foundation
import Network

/// Catches the browser's return from an MCP server's sign-in page. Claude Code runs on the host and expects the
/// return at `localhost:<port>/callback`, which the browser opens on this Mac: Desk listens there (IPv4 and IPv6
/// loopback, as `localhost` may be either) and hands the whole address back.
final class LoopbackCallback: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "tw.zyx.desk.callback")
    private var listeners: [NWListener] = []
    private var done: CheckedContinuation<String?, Never>?

    /// The address the browser opened, or nil when nothing came within `seconds` or the port is taken.
    static func wait(port: Int, seconds: Double = 300) async -> String? {
        guard let number = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        return await LoopbackCallback().run(port: number, seconds: seconds)
    }

    private func run(port: NWEndpoint.Port, seconds: Double) async -> String? {
        await withCheckedContinuation { continuation in
            lock.lock(); done = continuation; lock.unlock()
            var started = 0
            for host in ["127.0.0.1", "::1"] {
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: port)
                guard let listener = try? NWListener(using: parameters) else { continue }
                listener.newConnectionHandler = { [self] in serve($0, port: port.rawValue) }
                listener.start(queue: queue)
                lock.lock(); listeners.append(listener); lock.unlock()
                started += 1
            }
            if started == 0 { finish(nil); return }
            queue.asyncAfter(deadline: .now() + seconds) { [self] in finish(nil) }
        }
    }

    private func serve(_ connection: NWConnection, port: UInt16) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            let head = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let parts = head.split(separator: " ", maxSplits: 2)
            guard parts.count >= 2, parts[0] == "GET", parts[1].hasPrefix("/callback") else {
                reply(connection, "404 Not Found", "Not found.")
                return
            }
            reply(connection, "200 OK", Self.page)
            finish("http://localhost:\(port)\(parts[1])")
        }
    }

    /// What the browser shows once it is back: the result is in kilo, so this only says where to look.
    static let page = """
    <!doctype html><html><head><meta charset="utf-8"><title>kilo</title><style>
    html,body{height:100%;margin:0}
    body{display:flex;align-items:center;justify-content:center;font:17px -apple-system,system-ui,sans-serif;
    background:#f5f5f7;color:#1d1d1f}
    @media (prefers-color-scheme:dark){body{background:#1c1c1e;color:#f5f5f7}}
    main{text-align:center}p{margin:6px 0;opacity:.6}h1{font-size:22px;font-weight:600;margin:0}
    </style></head><body><main><h1>Back to kilo</h1><p>kilo finishes signing in. You can close this tab.</p></main></body></html>
    """

    private func reply(_ connection: NWConnection, _ status: String, _ text: String) {
        let body = Data(text.utf8)
        let type = text.hasPrefix("<!doctype") ? "text/html" : "text/plain"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func finish(_ url: String?) {
        lock.lock()
        let waiting = done
        done = nil
        let all = listeners
        listeners = []
        lock.unlock()
        all.forEach { $0.cancel() }
        waiting?.resume(returning: url)
    }
}
