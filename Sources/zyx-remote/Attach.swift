// The way in for a client on this host, such as Desk on a Mac that came by ssh: a Unix socket only this user may
// open. A client follows a conversation the phone also follows; it carries no token, since ssh already said who it is.
#if os(Linux)
import Foundation
import Glibc
import RemoteHost
import ZyxKit

/// `accept` that marks the connection close-on-exec in the same step, so no program this host starts at that
/// moment, such as Claude Code, inherits it. Glibc has it, and keeps it from Swift.
@_silgen_name("accept4")
private func accept4(_ socket: Int32, _ address: UnsafeMutablePointer<sockaddr>?, _ size: UnsafeMutablePointer<socklen_t>?,
                     _ flags: Int32) -> Int32

enum Attach {
    /// The most clients held at once; the next ones are dropped.
    static let crowd = 32
    /// The longest line a client may write: a message with pictures in it.
    static let longest = 48 * 1024 * 1024
    /// How long a client may take to say what it came for, and to read a line, in seconds.
    static let patience = (hello: 5, read: 30)

    /// The socket's path: in the folder that holds the token, which only this user may enter.
    static var path: String {
        ProcessInfo.processInfo.environment["ZYX_ATTACH"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/zyx/attach.sock").path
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
    static func serve() {
        let path = path
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        // The folder itself, not what a link there points at.
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, var address = address(path) else {
            return say("attach: \(folder) is not a folder of this user's alone")
        }
        // A socket left by the host that ran before: nothing else is removed.
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, unlink(path) == 0 else { return say("attach: \(path) is in the way") }
        }
        let socket = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard socket >= 0 else { return say("attach: no socket") }
        // Closed from the moment it exists: the mode is set by the mask, not after the bind.
        let before = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(before)
        guard bound == 0, listen(socket, 8) == 0 else { close(socket); return say("attach: cannot listen on \(path)") }
        say("attach: listening on \(path)")
        Thread.detachNewThread {
            while true {
                let connection = accept4(socket, nil, nil, Int32(SOCK_CLOEXEC.rawValue))
                if connection < 0 {
                    if [EINTR, ECONNABORTED, EAGAIN, EMFILE, ENFILE, ENOBUFS, ENOMEM].contains(errno) { usleep(100_000); continue }
                    return say("attach: stopped listening: \(String(cString: strerror(errno)))")
                }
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
                guard held.count <= Attach.longest else { return nil }
                let n = recv(connection, &piece, piece.count, 0)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return nil }
                held.append(contentsOf: piece[0..<n])
            }
        }
    }

    /// One client: it says what it came for on its first line, then a conversation's lines go both ways.
    private static func take(_ connection: Int32) {
        defer { close(connection) }
        wait(connection, SO_RCVTIMEO, seconds: patience.hello)
        wait(connection, SO_SNDTIMEO, seconds: patience.read)
        var reader = Reader(connection)
        guard let first = reader.next(), let hello = (try? JSONSerialization.jsonObject(with: first)) as? [String: Any]
        else { return }
        let sessions = Headless.shared
        if hello["list"] as? Bool == true {
            // The list the phone gets, and which of them run now.
            let list = (try? JSONEncoder().encode(sessions.list())).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
            let all: [String: Any] = ["sessions": list, "running": sessions.live().sorted()]
            write(connection, ((try? JSONSerialization.data(withJSONObject: all)) ?? Data("{}".utf8)) + Data([0x0A]))
            return
        }
        guard let id = hello["create"] as? Bool == true ? sessions.create() : hello["attach"] as? String,
              let client = sessions.attach(id, out: { write(connection, $0) }, shut: { shutdown(connection, Int32(SHUT_RDWR)) })
        else {
            write(connection, Data(#"{"type":"zyx_detached","reason":"missing"}"#.utf8) + Data([0x0A]))
            return
        }
        // A conversation is followed for as long as it takes.
        wait(connection, SO_RCVTIMEO, seconds: 0)
        // What a client wrote before it was let go is not taken after.
        while !client.left, let line = reader.next() { sessions.heard(line, from: client) }
        // The client left, or was let go: the conversation goes on without it.
        sessions.detach(client)
        client.drain()
    }

    // MARK: The client's side

    /// Runs as the client of the host on this machine, and never returns:
    /// `attach <id>` or `attach new` follows a conversation through stdin and stdout, `sessions` prints the list.
    static func client(_ arguments: [String]) -> Never {
        let hello: [String: Any]
        switch (arguments.first, arguments.dropFirst().first) {
        case ("sessions", nil): hello = ["list": true]
        case ("attach", "new"?): hello = ["create": true]
        case ("attach", let id?): hello = ["attach": id]
        default:
            FileHandle.standardError.write(Data("usage: zyx-remote [sessions | attach <id> | attach new]\n".utf8))
            exit(64)
        }
        signal(SIGPIPE, SIG_IGN)
        let socket = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard socket >= 0, var address = address(path), withUnsafePointer(to: &address, {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }) == 0, let first = try? JSONSerialization.data(withJSONObject: hello), write(socket, first + Data([0x0A])) else {
            // What a client reads when the host is not there: it may try again.
            print(#"{"type":"zyx_detached","reason":"offline"}"#)
            exit(69)
        }
        // What the person does, to the host: when it ends, the host is told so and lets this client go.
        Thread.detachNewThread {
            var piece = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let n = read(STDIN_FILENO, &piece, piece.count)
                if n < 0, errno == EINTR { continue }
                guard n > 0, write(socket, Data(piece[0..<n])) else { break }
            }
            shutdown(socket, Int32(SHUT_WR))
        }
        // What the host says, to the person, until the host lets go.
        var piece = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = recv(socket, &piece, piece.count, 0)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            var sent = 0
            while sent < n {
                let m = Glibc.write(STDOUT_FILENO, Array(piece[sent..<n]), n - sent)
                if m < 0, errno == EINTR { continue }
                if m <= 0 { exit(74) }
                sent += m
            }
        }
        exit(0)
    }
}
#endif
