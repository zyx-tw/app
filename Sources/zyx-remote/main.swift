// zyx-remote: the phone's remote on a Linux host, such as the VM that runs Claude Code all day. The Mac's zyx app
// serves the same routes through `RemoteServer`; this is only the listener, with plain sockets.
#if os(Linux)
import Foundation
import Glibc
import RemoteHost
import ZyxKit

/// The most connections held at once; the next ones are dropped.
let crowd = 16
/// Tailscale's interface on Linux: a connection that came any other way is never read.
let tailnet = "tailscale0"

let queue = DispatchQueue(label: "tw.zyx.remote")
/// One picture at a time: each read may hold 64 MB.
let pictures = DispatchQueue(label: "tw.zyx.remote.pictures")
/// One account read at a time, beside the pictures.
let accounts = DispatchQueue(label: "tw.zyx.remote.account")
let server = RemoteServer(register: nil) { line in
    FileHandle.standardError.write(Data("\(line)\n".utf8))
}
let held = NSLock()
nonisolated(unsafe) var live = 0

func say(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }

/// A socket on `address`:9878 that takes connections through the tailnet's interface only; nil when it cannot.
func listen(on address: String) -> Int32? {
    let socket = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    guard socket >= 0 else { return nil }
    var on: Int32 = 1
    setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
    // Bound to the interface, so a packet for this address that came in through the LAN is not taken.
    let bound = tailnet.withCString { setsockopt(socket, SOL_SOCKET, SO_BINDTODEVICE, $0, socklen_t(tailnet.utf8.count + 1)) }
    var local = sockaddr_in()
    local.sin_family = sa_family_t(AF_INET)
    local.sin_port = RemoteServer.port.bigEndian
    guard bound == 0, inet_pton(AF_INET, address, &local.sin_addr) == 1 else { close(socket); return nil }
    let done = withUnsafePointer(to: &local) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard done == 0, Glibc.listen(socket, Int32(crowd)) == 0 else { close(socket); return nil }
    return socket
}

/// Sends the answer, then closes the connection.
func reply(_ connection: Int32, _ code: Int, _ body: Data, _ type: String = "application/json") {
    let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\n"
        + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    let bytes = Data(head.utf8) + body
    bytes.withUnsafeBytes { raw in
        var sent = 0
        while sent < raw.count {
            let n = send(connection, raw.baseAddress! + sent, raw.count - sent, Int32(MSG_NOSIGNAL))
            if n <= 0 { break }
            sent += n
        }
    }
    shutdown(connection, Int32(SHUT_WR))
}

/// Reads one request from `connection` and answers it. A typed request is whole within 10 seconds; only one the
/// gate let in gets 60.
func serve(_ connection: Int32, from address: String) {
    defer { close(connection) }
    var wait = timeval(tv_sec: 10, tv_usec: 0)
    setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    let start = Date()
    var long = false
    var inbox = Data()
    var need: Int?
    var chunk = [UInt8](repeating: 0, count: 1 << 16)
    while true {
        guard Date().timeIntervalSince(start) < (long ? 60 : 10) else { return }
        // Never more than the body still owed, once its length is known.
        let most = need.map { max(1, min(chunk.count, $0 - inbox.count)) } ?? min(chunk.count, RemoteRequest.limit)
        let n = recv(connection, &chunk, most, 0)
        guard n > 0 else { return }
        inbox.append(contentsOf: chunk[0..<n])
        if let need, inbox.count < need { continue }
        switch RemoteRequest.read(inbox) {
        case .request(let request):
            let answer = queue.sync { server.decide(request, from: address) }
            switch answer {
            case .now(let code, let body): reply(connection, code, body)
            case .later(let work):
                let (code, body, type) = pictures.sync(execute: work)
                reply(connection, code, body, type)
            case .account(let work):
                let (code, body, type) = accounts.sync(execute: work)
                reply(connection, code, body, type)
            }
            return
        case .bad:
            return reply(connection, 400, Data())
        case .more:
            need = RemoteRequest.total(of: inbox)
            // A long body is taken only from who may send it, asked before it comes.
            if let need, need > RemoteRequest.limit + RemoteRequest.headLimit, !long {
                guard let head = RemoteRequest.head(of: inbox), queue.sync(execute: { server.mayStream(head, from: address) })
                else { return reply(connection, 403, Data()) }
                long = true
                inbox.reserveCapacity(need)
            }
        }
    }
}

/// Takes connections until the socket fails, as when the tailnet address goes away.
func accept(on socket: Int32) {
    while true {
        var peer = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let connection = withUnsafeMutablePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glibc.accept(socket, $0, &size) }
        }
        if connection < 0 {
            if errno == EINTR || errno == ECONNABORTED { continue }
            return
        }
        held.lock()
        guard live < crowd else { held.unlock(); close(connection); continue }
        live += 1
        held.unlock()
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &peer.sin_addr, &text, socklen_t(text.count))
        let address = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        DispatchQueue.global().async {
            serve(connection, from: address)
            held.lock()
            live -= 1
            held.unlock()
        }
    }
}

// tmux may leave before it reads a message: an error to report, not a signal that ends the server.
signal(SIGPIPE, SIG_IGN)
while true {
    // Listens once Tailscale is up; tries again each minute until then, and after the socket fails.
    if let address = queue.sync(execute: { server.prepare() }), let socket = listen(on: address) {
        say("listening on \(address) through \(tailnet)")
        accept(on: socket)
        close(socket)
        say("stopped listening: \(String(cString: strerror(errno)))")
    }
    sleep(60)
}
#else
print("zyx-remote runs on Linux; the Mac's zyx app serves the remote itself.")
#endif
