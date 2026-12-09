import AppKit
import Foundation
import ZyxKit

/// What this app's Desk opens onto. zyx's Desk starts Claude Code itself on a machine. kilo's shows the tabs kilod
/// keeps on a host, the same ones the phone shows: opening or closing a tab there opens or closes it everywhere.
public enum DeskHost {
    /// The ssh alias of the kilod host whose tabs Desk shows; nil when Desk starts its own sessions.
    @MainActor public static var followed: String?
    /// The app's name in its menu.
    @MainActor public static var name = "Kilo"
    /// The fixed name of the home conversation's tab, which stays first and cannot be closed; nil shows no home tab.
    @MainActor public static var homeTab: String?
    /// The app's own switches, shown in its menu between Hide and Quit.
    @MainActor public static var appItems: [NSMenuItem] = []
}

/// kilod, the daemon that keeps the sessions and their tabs on a host. Desk reaches its socket with `ssh -W`, so
/// sshd carries the connection and nothing of Desk's runs on the host: when Desk or the network goes, the
/// connection closes and kilod lets Desk go.
enum Kilod {
    /// The socket on the host; `ZYX_KILO_SOCKET` names another one, for checks.
    static let socket = ProcessInfo.processInfo.environment["ZYX_KILO_SOCKET"] ?? "/run/kilo/kilo.sock"

    /// A new connection to kilod on `host`, through the host's one tunnel; nil when it cannot be made. Blocks while
    /// the tunnel comes up, so call it off the main thread.
    nonisolated static func dial(_ host: String) -> FileHandle? {
        Tunnel.to(host).connect().map { FileHandle(fileDescriptor: $0, closeOnDealloc: true) }
    }

    /// The same, from the main actor.
    static func link(_ host: String) async -> FileHandle? {
        await Task.detached { dial(host) }.value
    }

    /// One line kilod reads.
    static func line(_ object: [String: Any]) -> Data {
        ((try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)) + Data([0x0A])
    }

    /// Asks kilod one thing and returns its answer as an object; nil when it did not answer within 20 seconds.
    static func ask(_ host: String, _ hello: [String: Any]) async -> [String: Any]? {
        await reply(host, hello) as? [String: Any]
    }

    /// The home conversation's id, with its tab open: kilod decides which it is.
    static func home(_ host: String) async -> String? {
        ((await reply(host, ["home": true]) as? [[String: Any]])?.first)?["id"] as? String
    }

    /// Asks kilod one thing and returns its answer, whatever JSON it is; nil when it did not answer within 20 seconds.
    static func reply(_ host: String, _ hello: [String: Any]) async -> Any? {
        let sent = line(hello)
        let first: Data? = await withCheckedContinuation { done in
            DispatchQueue.global().async {
                guard let link = dial(host) else { return done.resume(returning: nil) }
                // Never left waiting: past the time, a read gives up.
                var limit = timeval(tv_sec: 20, tv_usec: 0)
                setsockopt(link.fileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
                try? link.write(contentsOf: sent)
                var got = Data()
                while !got.contains(0x0A) {
                    let piece = link.availableData
                    if piece.isEmpty { break }
                    got.append(piece)
                }
                try? link.close()
                let first = got.split(separator: 0x0A).first.map { Data($0) } ?? Data()
                done.resume(returning: first)
            }
        }
        return first.flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    /// A new tab with a new conversation: its id.
    static func create(_ host: String) async -> String? { await ask(host, ["create": true])?["id"] as? String }

    /// A tab on a conversation kept there.
    static func open(_ id: String, on host: String) async -> Bool { await ask(host, ["open": id])?["ok"] as? Bool == true }

    /// Takes the conversation back to the record `at` (empty: before its first message), for every client.
    static func rewind(_ id: String, at: String, on host: String) async -> Bool {
        await ask(host, ["rewind": id, "at": at])?["ok"] as? Bool == true
    }

    /// Closes the tab, for every client: its Claude Code stops.
    @discardableResult
    static func close(_ id: String, on host: String) async -> Bool { await ask(host, ["close": id])?["ok"] as? Bool == true }

    /// Moves a tab to `place` in the order every client shows.
    static func move(_ id: String, to place: Int, on host: String) async -> Bool {
        await ask(host, ["move": id, "to": place])?["ok"] as? Bool == true
    }

    /// The latest conversations with no tab open, newest first. Nil when kilod did not answer.
    static func history(_ host: String) async -> [RemoteSession]? {
        guard let list = await ask(host, ["history": true])?["sessions"],
              let data = try? JSONSerialization.data(withJSONObject: list) else { return nil }
        return try? JSONDecoder().decode([RemoteSession].self, from: data)
    }
}

/// One ssh for every connection to kilod on a host. It forwards a socket of this Mac's to kilod's, so each tab, the
/// watch and each question are a connection to that socket instead of an ssh of their own. sshd still carries every
/// connection, so nothing of Desk's runs on the host.
final class Tunnel: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var all: [String: Tunnel] = [:]

    static func to(_ host: String) -> Tunnel {
        lock.lock(); defer { lock.unlock() }
        if let kept = all[host] { return kept }
        let made = Tunnel(host: host)
        all[host] = made
        return made
    }

    private let host: String
    /// The socket on this Mac, in a folder of this user's alone. A socket's path must stay under 104 bytes.
    let local: String
    private let lock = NSLock()
    private var process: Process?

    private init(host: String) {
        self.host = host
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("kilo")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        local = folder.appendingPathComponent("\(host.prefix(40)).sock").path
    }

    /// Starts the ssh unless it runs.
    private func up() {
        lock.lock(); defer { lock.unlock() }
        if let process, process.isRunning { return }
        if process == nil { Self.reap(local + ".pid") }
        unlink(local)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-N", "-T", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
                             "-o", "StreamLocalBindUnlink=yes", "-o", "StreamLocalBindMask=0177",
                             "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                             "-L", "\(local):\(Kilod.socket)", host]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        self.process = process
        try? String(process.processIdentifier).write(toFile: local + ".pid", atomically: true, encoding: .utf8)
    }

    /// Stops the ssh a zyx.app (or kilo.app, as it was) before this one left behind: one killed or crashed has no chance to stop its own.
    private static func reap(_ file: String) {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8), let pid = pid_t(text), pid > 1 else { return }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              String(cString: path) == "/usr/bin/ssh" else { return }
        kill(pid, SIGTERM)
    }

    /// A connection to kilod: the tunnel is started if it is down, and waited for up to 15 seconds.
    func connect() -> Int32? {
        for _ in 0..<150 {
            up()
            if let fd = dial() { return fd }
            usleep(100_000)
        }
        return nil
    }

    private func dial() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(local.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in bytes.enumerated() { raw[i] = byte }
        }
        let done = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard done == 0 else { close(fd); return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    /// Stops every tunnel, as the app quits.
    static func closeAll() {
        lock.lock(); defer { lock.unlock() }
        for tunnel in all.values { if let process = tunnel.process, process.isRunning { process.terminate() } }
    }
}

/// The tabs kilod keeps, followed for as long as Desk shows them: one connection to its socket that hears the tabs at once
/// and again on each change. A lost connection is made again three seconds later.
@MainActor
final class TabWatch {
    private let host: String
    private let heard: @MainActor ([RemoteSession], Set<String>) -> Void
    private var link: FileHandle?
    private var connecting = false
    private var stopped = false

    init(host: String, heard: @escaping @MainActor ([RemoteSession], Set<String>) -> Void) {
        self.host = host
        self.heard = heard
    }

    func start() {
        guard !stopped, link == nil, !connecting else { return }
        connecting = true
        Task {
            let made = await Kilod.link(host)
            connecting = false
            guard !stopped else { try? made?.close(); return }
            guard let made else { again(); return }
            follow(made)
        }
    }

    private func follow(_ link: FileHandle) {
        struct Tabs: Decodable { let type: String; let tabs: [RemoteSession]; let running: [String] }
        let buffer = LineBuffer()
        link.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                Task { @MainActor in self?.lost(handle) }
                return
            }
            for line in buffer.add(data) {
                guard let tabs = try? JSONDecoder().decode(Tabs.self, from: line), tabs.type == "kilo_tabs" else { continue }
                Task { @MainActor in self?.heard(tabs.tabs, Set(tabs.running)) }
            }
        }
        // The connection stays open: its end is how kilod learns this watch left.
        try? link.write(contentsOf: Kilod.line(["watch": true]))
        self.link = link
    }

    /// The connection closed: it is made again three seconds later.
    private func lost(_ handle: FileHandle) {
        guard handle === link else { return }
        try? handle.close()
        link = nil
        again()
    }

    private func again() {
        guard !stopped else { return }
        Task { try? await Task.sleep(for: .seconds(3)); start() }
    }

    /// Hears the tabs anew: the watch is made again, and kilod tells it the tabs at once.
    func refresh() {
        guard let link else { return start() }
        link.readabilityHandler = nil
        try? link.close()
        self.link = nil
        start()
    }

    func stop() {
        stopped = true
        link?.readabilityHandler = nil
        try? link?.close()
        link = nil
    }
}

/// Bytes cut into lines, from any thread.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()

    func add(_ data: Data) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        pending.append(data)
        var lines: [Data] = []
        while let end = pending.firstIndex(of: 0x0A) {
            lines.append(Data(pending[pending.startIndex..<end]))
            pending = Data(pending[pending.index(after: end)...])
        }
        return lines
    }
}

/// The machine a session runs on: an ssh alias, or `local` for this Mac.
enum Host {
    /// Runs a shell command there and returns whether it succeeded, with what it printed.
    static func run(_ host: String, _ command: String, input: Data? = nil) async -> (ok: Bool, output: String) {
        let process = Process()
        if host == "local" {
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-T", host, command]
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let stdin = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        // The output is read while the command runs: a long one would fill the pipe and stall it otherwise.
        return await withCheckedContinuation { done in
            DispatchQueue.global().async {
                do { try process.run() } catch { done.resume(returning: (false, error.localizedDescription)); return }
                if let input {
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                done.resume(returning: (process.terminationStatus == 0, String(decoding: data, as: UTF8.self)))
            }
        }
    }

    /// One word for the shell, quoted.
    static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs `claude` there with these arguments.
    static func claude(_ host: String, _ args: [String]) async -> (ok: Bool, output: String) {
        await run(host, "claude " + args.map(quote).joined(separator: " "))
    }
}

/// Ghostty, with Claude Code running a command on the session's machine: for the sign-ins and claude.ai pages
/// that Claude Code only shows in a terminal.
enum TerminalWindow {
    @discardableResult
    static func open(host: String, folder: String, command: String) -> Bool {
        let claude = "cd \(folder) && claude \(Host.quote(command))"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        let run = host == "local" ? ["/bin/zsh", "-lc", claude] : ["/usr/bin/ssh", "-t", host, claude]
        process.arguments = ["-na", "Ghostty", "--args", "-e"] + run
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
