// kilod: the daemon on kilo, the VM that runs Claude Code all day. It owns every session and the tabs they sit in;
// the phone (over the tailnet, the same routes as the Mac's zyx app) and kilo on a Mac (over `ssh -W` to its socket)
// only show them. systemd runs it as `kilo.service`; it is never started by hand or by a client.
#if os(Linux)
import Foundation
import Glibc
import RemoteHost
import ZyxKit

func say(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }

// Every client is served on a thread of its own, and each read of a conversation parses megabytes that are freed at
// its end. glibc keeps what was freed in each thread's arena rather than handing it back: kilod grew from 20 MB to
// 297 MB in 35 minutes (12-09) with nothing held. What is free goes back every 30 seconds. (Fewer arenas, tried as
// well, made threads share them and the peak twice as high.)
@_silgen_name("malloc_trim") func mallocTrim(_ pad: Int) -> Int32
let trimming = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tw.zyx.remote.trim"))
trimming.schedule(deadline: .now() + 30, repeating: 30)
trimming.setEventHandler { _ = mallocTrim(0) }
trimming.resume()


/// The most connections held at once; the next ones are dropped.
let crowd = 16
/// Tailscale's interface on Linux: a connection that came any other way is never read. A check's kilod may name another
/// (`RemoteServer.checks`).
let tailnet = RemoteServer.checks("KILO_TAILNET") ?? "tailscale0"

let queue = DispatchQueue(label: "tw.zyx.remote")
/// One picture at a time: each read may hold 64 MB.
let pictures = DispatchQueue(label: "tw.zyx.remote.pictures")
/// One account read at a time, beside the pictures.
let accounts = DispatchQueue(label: "tw.zyx.remote.account")
/// Kilo's messages as the iPhone app's notifications: idle until Apple's key is in the state folder.
let pusher = Pusher()
let server = RemoteServer(register: { pusher.register($0) }) { line in
    FileHandle.standardError.write(Data("\(line)\n".utf8))
}
let held = NSLock()
nonisolated(unsafe) var live = 0

/// A socket on `address`:9878 that takes connections through the tailnet's interface only; nil when it cannot.
func listen(on address: String) -> Int32? {
    let socket = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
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
    guard done == 0, Glibc.listen(socket, Int32(crowd)) == 0 else { let error = errno; close(socket); errno = error; return nil }
    return socket
}

/// Sends the answer while time is left before `deadline`, then closes the connection's sending side.
func reply(_ connection: Int32, _ code: Int, _ body: Data, _ type: String = "application/json", until deadline: TimeInterval) {
    let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\n"
        + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    let bytes = Data(head.utf8) + body
    bytes.withUnsafeBytes { raw in
        var sent = 0
        // Each piece may wait only for what is left: a caller that reads slowly cannot hold the slot.
        while sent < raw.count, limit(connection, until: deadline) {
            let n = send(connection, raw.baseAddress! + sent, raw.count - sent, Int32(MSG_NOSIGNAL))
            if n <= 0 { break }
            sent += n
        }
    }
    shutdown(connection, Int32(SHUT_WR))
}

/// Sets how long the next read or write on `connection` may wait: what is left of `until`, at least 10 ms.
func limit(_ connection: Int32, until deadline: TimeInterval) -> Bool {
    let left = deadline - ProcessInfo.processInfo.systemUptime
    guard left > 0 else { return false }
    var wait = timeval(tv_sec: Int(left), tv_usec: Int((left - left.rounded(.down)) * 1_000_000))
    if wait.tv_sec == 0 && wait.tv_usec < 10_000 { wait.tv_usec = 10_000 }
    setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    return true
}

/// Reads one request from `connection` and answers it. A typed request is whole within 10 seconds of the
/// connection; only one the gate let in gets 60. Every read, the work, and the answer count against that time,
/// measured on the clock that does not jump.
func serve(_ connection: Int32, from address: String) {
    defer { close(connection) }
    let start = ProcessInfo.processInfo.systemUptime
    var deadline = start + 10
    var inbox = Data()
    var need: Int?
    var chunk = [UInt8](repeating: 0, count: 1 << 16)
    /// Answers while time is left; past it, the connection closes with no answer.
    func answer(_ code: Int, _ body: Data, _ type: String = "application/json") {
        reply(connection, code, body, type, until: deadline)
    }
    while true {
        guard limit(connection, until: deadline) else { return }
        // Never more than the body still owed, once its length is known.
        let most = need.map { max(1, min(chunk.count, $0 - inbox.count)) } ?? min(chunk.count, RemoteRequest.limit)
        let n = recv(connection, &chunk, most, 0)
        // A read that ended past the deadline does not count.
        guard n > 0, ProcessInfo.processInfo.systemUptime < deadline else { return }
        inbox.append(contentsOf: chunk[0..<n])
        if let need, inbox.count < need { continue }
        switch RemoteRequest.read(inbox) {
        case .request(let request):
            let decided = queue.sync { () -> RemoteServer.Answer? in
                // Work that waited its turn past the deadline is not done: the phone has given up on it.
                ProcessInfo.processInfo.systemUptime < deadline ? server.decide(request, from: address) : nil
            }
            switch decided {
            case nil: return
            case .now(let code, let body)?:
                // An answer the gate let out gets the longer time to leave.
                if code == 200 { deadline = start + 60 }
                answer(code, body)
            case .later(let work)?:
                deadline = start + 60
                let done = pictures.sync { ProcessInfo.processInfo.systemUptime < deadline ? work() : nil }
                if let (code, body, type) = done { answer(code, body, type) }
            case .account(let work)?:
                deadline = start + 60
                let done = accounts.sync { ProcessInfo.processInfo.systemUptime < deadline ? work() : nil }
                if let (code, body, type) = done { answer(code, body, type) }
            case .held(let work)?:
                deadline = start + 60
                let (code, body, type) = work()
                answer(code, body, type)
            }
            return
        case .bad:
            return answer(400, Data())
        case .more:
            need = RemoteRequest.total(of: inbox)
            // A long body is taken only from who may send it, asked before it comes.
            if let need, need > RemoteRequest.limit + RemoteRequest.headLimit, deadline < start + 60 {
                guard let head = RemoteRequest.head(of: inbox), queue.sync(execute: { server.mayStream(head, from: address) })
                else { return answer(403, Data()) }
                deadline = start + 60
                inbox.reserveCapacity(need)
            }
        }
    }
}

/// Takes connections until the socket fails, as when the tailnet address goes away.
func accept(on socket: Int32, _ deaf: Deaf) {
    while true {
        var peer = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let connection = withUnsafeMutablePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept4(socket, $0, &size, Int32(SOCK_CLOEXEC.rawValue)) }
        }
        if connection < 0 {
            if Deaf.full.contains(errno) { deaf.failed(errno); usleep(200_000); continue }
            // A caller that left before it was taken, or a passing network error: the socket itself is fine.
            if [EINTR, ECONNABORTED, EAGAIN, EWOULDBLOCK, ECONNRESET, EPROTO, ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH,
                ENONET, ENOPROTOOPT, EOPNOTSUPP, EPERM].contains(errno) { continue }
            return
        }
        deaf.hears()
        held.lock()
        guard live < crowd else { held.unlock(); close(connection); continue }
        live += 1
        held.unlock()
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &peer.sin_addr, &text, socklen_t(text.count))
        let address = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        // A thread of its own: a caller that sends slowly holds only its own thread, never the shared pool that
        // runs the timers stopping Tailscale and Claude Code. At most `crowd` of them.
        Thread.detachNewThread {
            serve(connection, from: address)
            held.lock()
            live -= 1
            held.unlock()
        }
    }
}

/// Leaves unless this is the one host here: called with no arguments (or `--version`, which answers and leaves), and holding the lock no other kilod holds.
func claim() {
    // `--version` answers what this build is and leaves; it touches no lock, so it runs beside kilo.service.
    if CommandLine.arguments.dropFirst() == ["--version"] {
        print("kilod \(Build.line)")
        exit(0)
    }
    // It takes no other arguments: anything else is a mistake, not a second host.
    guard CommandLine.arguments.count == 1 else {
        say("usage: kilod [--version] (run by kilo.service; clients use its socket)")
        exit(64)
    }
    // The host's permission mode for every tab (issue #430): an unknown one starts nothing, rather than another mode.
    guard Headless.permissionMode != nil else {
        say(PermissionMode.refusal(ProcessInfo.processInfo.environment["KILO_PERMISSION_MODE"] ?? ""))
        exit(78)
    }
    // One host per socket: a second one leaves at once instead of waiting beside the first, or taking the socket.
    // The lock sits beside the socket, so every kilod that would serve it takes the same one; it is held, open,
    // for as long as this process lives.
    let path = Clients.path + ".lock"
    let file = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard file >= 0 else {
        say("kilod: cannot open \(path) (systemd makes its folder; is kilo.service running it?)")
        exit(78)
    }
    guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
        say("kilod already runs here (\(path))")
        exit(75)
    }
}

/// Takes the cgroup systemd delegated (`Delegate=yes`): kilod moves itself into `kilod/` inside it, so each Claude
/// Code can have a group of its own beside it. Without a delegated group, process groups are all there is.
func delegate() {
    guard let line = try? String(contentsOfFile: "/proc/self/cgroup", encoding: .utf8)
            .split(separator: "\n").first(where: { $0.hasPrefix("0::") }) else { return }
    let root = "/sys/fs/cgroup" + line.dropFirst(3)
    // Only a service of kilo's own (kilo.service, or a check's kilo-check-….service): a kilod started by hand never
    // touches the cgroup it was started in.
    let unit = root.split(separator: "/").last.map(String.init) ?? ""
    guard unit.hasPrefix("kilo"), unit.hasSuffix(".service"), access(root + "/cgroup.procs", W_OK) == 0 else { return }
    let own = root + "/kilod"
    guard mkdir(own, 0o755) == 0 || errno == EEXIST,
          (try? "\(getpid())".write(toFile: own + "/cgroup.procs", atomically: false, encoding: .utf8)) != nil else {
        return say("cgroup: cannot move into \(own); closing a tab stops its process group only")
    }
    Headless.groups = root
    say("cgroup: each session runs in a group of its own under \(root)")
}

claim()
delegate()
// Each message Kilo leaves in the home conversation reaches the zyx app as a notification.
// A program here that could ssh into this host would pass for the person on the socket (`SocketPeer`).
if let name = ProcessInfo.processInfo.environment["KILO_PERSON_NAME"], !name.isEmpty {
    say("warning: KILO_PERSON_NAME=\(name) is set: any program of that name counts as the person (for checks only)")
}
if SocketPeer.selfAuthorized() { say("warning: this host's own ssh key may log in here; a program could pass for the person") }
Headless.homeSaid = { pusher.notify($0, showable: true) }
Headless.personTold = { pusher.notify($0) }
// One line for each, without the question: the log shows a question was told, not what it asked.
Headless.homeAsked = { say("push: a question in home"); pusher.notify($0, showable: true) }
// From the first start that keeps the person from turns they did not begin; read now, so it is kept now.
say("quiet since \(Headless.quietSince)")
say("open since \(Headless.openSince)")
// tmux may leave before it reads a message: an error to report, not a signal that ends the server.
signal(SIGPIPE, SIG_IGN)
// The tabs a previous kilod left running are taken over before anything is served: no second Claude Code may start
// on one of them.
Headless.shared.adopt()
// Without its socket kilod is of no use to a Mac: it stops, and systemd starts it again.
guard Clients.serve() else { exit(1) }
// The conversations the last stop cut off go on, each in its own Claude Code.
DispatchQueue.global().async { Headless.shared.resume() }
let leaks = LeakWatch()
leaks.start()
let deaf = Deaf("tailnet")
while true {
    // Listens once Tailscale is up, and again after the socket fails.
    if let address = queue.sync(execute: { server.prepare() }) {
        if let socket = listen(on: address) {
            say("listening on \(address) through \(tailnet)")
            accept(on: socket, deaf)
            close(socket)
            say("stopped listening: \(String(cString: strerror(errno)))")
        } else {
            // Tailscale is up and names an address, yet kilod cannot listen on it. A check's kilod on the same host finds
            // it taken by the service's: it has its own socket, and goes on.
            let error = errno
            if error != EADDRINUSE || ProcessInfo.processInfo.environment["KILO_SOCKET"]?.isEmpty != false { deaf.failed(error) }
        }
    } else {
        // Without a descriptor Tailscale cannot even be asked. Otherwise it is down or signed out: a new kilod would
        // hear no more than this one, so it waits, and the Mac's socket goes on.
        let free = open("/dev/null", O_RDONLY | O_CLOEXEC)
        if free >= 0 { close(free) } else { deaf.failed(errno) }
    }
    sleep(5)
}
#else
print("kilod runs on Linux; the Mac's zyx app serves the remote itself.")
#endif
