import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

#if canImport(Glibc)
/// `pipe` that marks both ends close-on-exec in the same step, so no other child started at that moment inherits
/// them. Glibc has it, and keeps it from Swift.
@_silgen_name("pipe2")
private func pipe2(_ ends: UnsafeMutablePointer<Int32>, _ flags: Int32) -> Int32
#endif

/// Runs a program and takes its answer: the one way kilod starts a short-lived child.
///
/// Not Foundation's `Process`: on Linux it is never freed unless the thread that started it waits for it
/// (`waitUntilExit`), and it keeps its pipes open, so each read of an account's usage left 2 descriptors behind until
/// kilod could take no connection (issue #455). Here both ends are closed and the child is waited for on every way
/// out: an answer, a failure, the deadline, a program that does not start.
///
/// A caller must ignore SIGPIPE (kilod does): a child may end before it read what it is sent.
public enum Child {
    /// What a finished child left: how it exited, and what it printed.
    public struct Done: Sendable {
        /// The exit code; 128 and the signal's number for a child a signal ended.
        public let status: Int32
        public let output: Data
        public var ok: Bool { status == 0 }
    }

    /// Runs the program at `path` to its end, with `input` on its standard input: nil when it did not start, took longer
    /// than `seconds` or printed more than `most` bytes, and it is stopped then. Its errors go nowhere.
    public static func run(_ path: String, _ arguments: [String], environment: [String: String]? = nil, folder: URL? = nil,
                           input: Data = Data(), within seconds: TimeInterval, most: Int = 64 << 20) -> Done? {
        guard let child = Running(path, arguments, environment: environment, folder: folder) else { return nil }
        defer { child.close() }
        let end = ProcessInfo.processInfo.systemUptime + seconds
        var output = Data()
        let whole = child.talk(input, thenClose: true, until: end) { chunk in
            output.append(chunk)
            return output.count <= most
        }
        guard whole, let status = child.wait(until: end) else { child.stop(); return nil }
        return Done(status: status, output: output)
    }

    /// Runs a program that goes on until it is stopped: sends it `input`, gives `answer` each whole line it prints, and
    /// stops it once `answer` is true. False when it ended, took longer than `seconds` or printed more than `most`
    /// bytes in one line before that. Does not wait for the stop: the child is ended and reaped behind it.
    @discardableResult
    public static func ask(_ path: String, _ arguments: [String], environment: [String: String]? = nil, folder: URL? = nil,
                           input: Data, within seconds: TimeInterval, most: Int = 4 << 20, answer: (Data) -> Bool) -> Bool {
        guard let child = Running(path, arguments, environment: environment, folder: folder) else { return false }
        defer {
            child.close()
            DispatchQueue.global().async { child.stop() }
        }
        var pending = Data()
        var answered = false
        _ = child.talk(input, thenClose: false, until: ProcessInfo.processInfo.systemUptime + seconds) { chunk in
            pending.append(chunk)
            while let end = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[pending.startIndex..<end])
                pending = Data(pending[pending.index(after: end)...])
                if answer(line) { answered = true; return false }
            }
            return pending.count <= most
        }
        return answered
    }

    /// A started child, with this side's end of its input and output. Used by one thread at a time.
    private final class Running: @unchecked Sendable {
        private let pid: pid_t
        private var input: Int32
        private var output: Int32
        private var reaped = false

        init?(_ path: String, _ arguments: [String], environment: [String: String]?, folder: URL?) {
            guard let toChild = Self.pipe() else { return nil }
            guard let fromChild = Self.pipe() else { Self.close(toChild.read, toChild.write); return nil }
            var pid: pid_t = 0
            let started = Self.spawn(path, arguments, environment: environment, folder: folder,
                                     input: toChild.read, output: fromChild.write, pid: &pid)
            Self.close(toChild.read, fromChild.write)
            guard started else { Self.close(toChild.write, fromChild.read); return nil }
            self.pid = pid
            input = toChild.write
            output = fromChild.read
            // Neither a child that does not read nor one that does not write may hold the caller past its deadline.
            for end in [input, output] { _ = fcntl(end, F_SETFL, fcntl(end, F_GETFL) | O_NONBLOCK) }
        }

        /// Both ends on this side, once.
        func close() {
            Self.close(input, output)
            input = -1
            output = -1
        }

        /// Writes `data` and hands on what comes back until the output ends (true), `take` wants no more, or the time
        /// is up (false).
        func talk(_ data: Data, thenClose: Bool, until end: TimeInterval, take: (Data) -> Bool) -> Bool {
            var left = data
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while true {
                if left.isEmpty, thenClose, input >= 0 { Self.close(input); input = -1 }
                let time = end - ProcessInfo.processInfo.systemUptime
                guard time > 0 else { return false }
                // poll passes over a descriptor below 0.
                var ends = [pollfd(fd: output, events: Int16(POLLIN), revents: 0),
                            pollfd(fd: left.isEmpty ? -1 : input, events: Int16(POLLOUT), revents: 0)]
                let ready = poll(&ends, 2, Int32(min(time * 1000 + 1, 60_000)))
                if ready < 0, errno != EINTR { return false }
                guard ready > 0 else { continue }
                if ends[1].revents != 0 {
                    let wrote = left.withUnsafeBytes { systemWrite(input, $0.baseAddress, $0.count) }
                    if wrote > 0 { left = Data(left.dropFirst(wrote)) }
                    // It reads no more: what it printed still counts.
                    else if wrote < 0, errno != EINTR, errno != EAGAIN { left = Data() }
                }
                if ends[0].revents != 0 {
                    let got = systemRead(output, &buffer, buffer.count)
                    if got == 0 { return true }
                    if got < 0 { if errno == EINTR || errno == EAGAIN { continue }; return false }
                    if !take(Data(buffer[0..<got])) { return false }
                }
            }
        }

        /// How the child exited, waited for until `end`; nil when it still runs then.
        func wait(until end: TimeInterval) -> Int32? {
            var pause: UInt32 = 500
            while !reaped {
                var status: Int32 = 0
                let got = waitpid(pid, &status, WNOHANG)
                if got == pid {
                    reaped = true
                    let signal = status & 0x7f
                    return signal != 0 ? 128 + signal : (status >> 8) & 0xff
                }
                if got < 0, errno != EINTR { reaped = true; return nil }
                guard ProcessInfo.processInfo.systemUptime < end else { return nil }
                usleep(pause)
                pause = min(pause * 2, 20_000)
            }
            return nil
        }

        /// Asks the child and what it started to stop, makes them after 2 seconds, and reaps the child.
        func stop() {
            guard !reaped else { return }
            kill(-pid, SIGTERM)
            guard wait(until: ProcessInfo.processInfo.systemUptime + 2) == nil, !reaped else { return }
            kill(-pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            reaped = true
        }

        private static func close(_ ends: Int32...) {
            for end in ends where end >= 0 { _ = systemClose(end) }
        }

        private static func pipe() -> (read: Int32, write: Int32)? {
            var ends: [Int32] = [-1, -1]
            #if canImport(Glibc)
            guard pipe2(&ends, O_CLOEXEC) == 0 else { return nil }
            #else
            guard Darwin.pipe(&ends) == 0 else { return nil }
            for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
            // The Mac's tests ignore no SIGPIPE.
            _ = fcntl(ends[1], F_SETNOSIGPIPE, 1)
            #endif
            return (ends[0], ends[1])
        }

        /// Starts the program in a process group of its own, with the signals a program expects at its start: the
        /// thread that calls may block some, and kilod ignores SIGPIPE.
        private static func spawn(_ path: String, _ arguments: [String], environment: [String: String]?, folder: URL?,
                                  input: Int32, output: Int32, pid: inout pid_t) -> Bool {
            #if canImport(Glibc)
            var actions = posix_spawn_file_actions_t()
            var attributes = posix_spawnattr_t()
            #else
            var actions: posix_spawn_file_actions_t?
            var attributes: posix_spawnattr_t?
            #endif
            guard posix_spawn_file_actions_init(&actions) == 0 else { return false }
            defer { posix_spawn_file_actions_destroy(&actions) }
            guard posix_spawnattr_init(&attributes) == 0 else { return false }
            defer { posix_spawnattr_destroy(&attributes) }
            posix_spawn_file_actions_adddup2(&actions, input, 0)
            posix_spawn_file_actions_adddup2(&actions, output, 1)
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
            if let folder { posix_spawn_file_actions_addchdir_np(&actions, folder.path) }
            var none = sigset_t(), usual = sigset_t()
            sigemptyset(&none)
            sigemptyset(&usual)
            sigaddset(&usual, SIGPIPE)
            posix_spawnattr_setsigmask(&attributes, &none)
            posix_spawnattr_setsigdefault(&attributes, &usual)
            posix_spawnattr_setpgroup(&attributes, 0)
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
            let argv = ([path] + arguments).map { strdup($0) } + [nil]
            defer { for one in argv { free(one) } }
            let envp = (environment ?? ProcessInfo.processInfo.environment).map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { for one in envp { free(one) } }
            return posix_spawn(&pid, path, &actions, &attributes, argv, envp) == 0
        }
    }
}

// The system's own, under names no method above takes.
private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int { read(fd, buffer, count) }
private func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer?, _ count: Int) -> Int { write(fd, buffer, count) }
private func systemClose(_ fd: Int32) -> Int32 { close(fd) }
