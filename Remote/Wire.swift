import Foundation
import Network

/// One request to kilod and its answer, over a plain TCP connection on the tailnet: the app's `RemoteAPI` and the
/// share sheet's Kilo both talk through it. Plain TCP, because the tailnet already encrypts it and URLSession
/// refuses HTTP to an address.
struct KiloWire: Sendable {
    let host: String
    let token: String

    /// Why a request has no answer: `unreachable` when kilod never took the connection, so the request was not sent
    /// and is safe to send again.
    struct Unanswered: Error {
        var unreachable: Bool
    }

    /// kilo as the build knows it (`RemoteMachines` in the Info.plist, from `Secrets.xcconfig`), nil when it does not.
    static var kilo: KiloWire? {
        let rows = Bundle.main.object(forInfoDictionaryKey: "RemoteMachines") as? [[String: Any]] ?? []
        return rows.lazy.compactMap { row -> KiloWire? in
            guard let host = row["Host"] as? String, let token = row["Token"] as? String,
                  !host.isEmpty, !token.isEmpty, !host.hasPrefix("$(") else { return nil }
            return KiloWire(host: host, token: token)
        }.first
    }

    func request(_ method: String, _ path: String, payload: Data?, type: String = "application/json", extra: String = "") -> Data {
        var head = "\(method) /\(path) HTTP/1.1\r\nHost: \(host)\r\nAuthorization: Bearer \(token)\r\nConnection: close\r\n" + extra
        if payload != nil { head += "Content-Type: \(type)\r\n" }
        head += "Content-Length: \(payload?.count ?? 0)\r\n\r\n"
        return Data(head.utf8) + (payload ?? Data())
    }

    /// Sends one request and reads the answer until kilod closes: the status and the body.
    func exchange(_ request: Data, timeout: Double = 30) async throws -> (Int, Data) {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 9878, using: .tcp)
        let once = Once()
        let reached = Once()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Int, Data), Error>) in
                let finish: @Sendable (Result<(Int, Data), Error>) -> Void = { result in
                    guard once.first() else { return }
                    connection.cancel()
                    continuation.resume(with: result)
                }
                let queue = DispatchQueue(label: "tw.zyx.remote.client")
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        _ = reached.first()
                        connection.send(content: request, completion: .contentProcessed { error in
                            if error != nil { return finish(.failure(Unanswered(unreachable: false))) }
                            Self.read(connection, so: Data(), finish)
                        })
                    case .failed(let error), .waiting(let error):
                        #if DEBUG
                        print("remote: no connection: \(error)")
                        #endif
                        finish(.failure(Unanswered(unreachable: reached.first())))
                    default: break
                    }
                }
                queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(Unanswered(unreachable: reached.first()))) }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func read(_ connection: NWConnection, so far: Data, _ finish: @escaping @Sendable (Result<(Int, Data), Error>) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            let all = far + (data ?? Data())
            guard done || error != nil else { return read(connection, so: all, finish) }
            // "HTTP/1.1 200 OK", headers, a blank line, the body.
            guard let split = all.range(of: Data("\r\n\r\n".utf8)),
                  let status = String(decoding: all[..<split.lowerBound], as: UTF8.self).split(separator: " ").dropFirst().first.flatMap({ Int($0) })
            else { return finish(.failure(Unanswered(unreachable: false))) }
            finish(.success((status, Data(all[split.upperBound...]))))
        }
    }

    /// Lets the first of several endings win.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if used { return false }
            used = true
            return true
        }
    }
}
