import AppKit
import Foundation
import ZyxKit

/// What this app's Desk opens onto. zyx's Desk starts Claude Code itself on a machine. kilo's shows the tabs kilod
/// keeps on a host, the same ones the phone shows: opening or closing a tab there opens or closes it everywhere.
public enum DeskHost {
    /// The ssh alias of the kilod host whose tabs Desk shows; nil when Desk starts its own sessions.
    @MainActor public static var followed: String?
    /// The app's name in its menu.
    @MainActor public static var name = "zyx"
    /// The app's own switches, shown in its menu between Hide and Quit.
    @MainActor public static var appItems: [NSMenuItem] = []
}

/// kilod, the daemon that keeps the sessions and their tabs on a host. Desk reaches its socket with `ssh -W`, so
/// sshd carries the connection and nothing of Desk's runs on the host: when Desk or the network goes, the
/// connection closes and kilod lets Desk go.
enum Kilod {
    /// The socket on the host; `ZYX_KILO_SOCKET` names another one, for checks.
    static let socket = ProcessInfo.processInfo.environment["ZYX_KILO_SOCKET"] ?? "/run/kilo/kilo.sock"

    /// ssh's arguments for a connection to the socket on `host`.
    static func ssh(_ host: String) -> [String] {
        ["-T", "-o", "BatchMode=yes", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "-W", socket, host]
    }

    /// One line kilod reads.
    static func line(_ object: [String: Any]) -> Data {
        ((try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)) + Data([0x0A])
    }

    /// Asks kilod one thing and returns its answer; nil when it did not answer within 20 seconds.
    static func ask(_ host: String, _ hello: [String: Any]) async -> [String: Any]? {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                process.arguments = ssh(host)
                let input = Pipe(), output = Pipe()
                process.standardInput = input
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { return done.resume(returning: nil) }
                // Never left behind: past the time, the ssh is stopped and the read below ends.
                let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timer)
                try? input.fileHandleForWriting.write(contentsOf: line(hello))
                var got = Data()
                while !got.contains(0x0A) {
                    let piece = output.fileHandleForReading.availableData
                    if piece.isEmpty { break }
                    got.append(piece)
                }
                timer.cancel()
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
                let first = got.split(separator: 0x0A).first.map { Data($0) } ?? Data()
                done.resume(returning: (try? JSONSerialization.jsonObject(with: first)) as? [String: Any])
            }
        }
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

/// The tabs kilod keeps, followed for as long as Desk shows them: one ssh to its socket that hears the tabs at once
/// and again on each change. A lost connection is made again three seconds later.
@MainActor
final class TabWatch {
    private let host: String
    private let heard: @MainActor ([RemoteSession], Set<String>) -> Void
    private var process: Process?
    private var stopped = false

    init(host: String, heard: @escaping @MainActor ([RemoteSession], Set<String>) -> Void) {
        self.host = host
        self.heard = heard
    }

    func start() {
        guard !stopped, process == nil else { return }
        struct Tabs: Decodable { let type: String; let tabs: [RemoteSession]; let running: [String] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = Kilod.ssh(host)
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let reading = output.fileHandleForReading
        let buffer = LineBuffer()
        reading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            for line in buffer.add(data) {
                guard let tabs = try? JSONDecoder().decode(Tabs.self, from: line), tabs.type == "kilo_tabs" else { continue }
                Task { @MainActor in self?.heard(tabs.tabs, Set(tabs.running)) }
            }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.process = nil
                guard !self.stopped else { return }
                try? await Task.sleep(for: .seconds(3))
                self.start()
            }
        }
        do { try process.run() } catch {
            Task { @MainActor [weak self] in try? await Task.sleep(for: .seconds(3)); self?.start() }
            return
        }
        // The input stays open: its end is how kilod learns this watch left.
        try? input.fileHandleForWriting.write(contentsOf: Kilod.line(["watch": true]))
        self.process = process
    }

    /// Hears the tabs anew: the watch is made again, and kilod tells it the tabs at once.
    func refresh() {
        if let process, process.isRunning { process.terminate() } else { start() }
    }

    func stop() {
        stopped = true
        if let process, process.isRunning { process.terminate() }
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
