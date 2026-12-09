import Foundation
import ZyxKit

/// The tmux server that runs the Claude Code sessions: on the Mac, inside the terminal app; on a Linux host, alone.
public enum Terminal {
    public static let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    /// The tmux server to talk to: the default one, or one of its own (`-S`), as `kilo-tui` runs each Claude Code
    /// in a server nobody else types into. Set once, before any call.
    nonisolated(unsafe) public static var socket: String?
    /// What a new tab types to start Claude Code: `ZYX_CLAUDE` on a host that picks an account, else `claude`.
    /// The shell leaves with it, so ending the session (`/exit`, or End on the phone) closes its tab too.
    private static let start = (ProcessInfo.processInfo.environment["ZYX_CLAUDE"].flatMap { $0.isEmpty ? nil : $0 } ?? "claude") + "; exit"

    /// Opens a new tab in the tmux session the person has attached, or the first one, and starts Claude Code
    /// in it. With no tmux session yet, as on a host nobody is signed in to, it makes one named `main`.
    /// The session is listed once Claude Code writes its session file.
    /// `behind` leaves the tab the person is on in front, for a tab opened from afar.
    /// Where a new tab starts: `ZYX_DIR` on a host that sets one, else home. Claude Code trusts home for one
    /// session only and asks each time, so a host that opens sessions from afar points this at a trusted folder.
    private static let folder = ProcessInfo.processInfo.environment["ZYX_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        ?? FileManager.default.homeDirectoryForCurrentUser.path

    public static func newSession(behind: Bool) -> Bool {
        let home = folder
        var session = Notice.home(sessions: run(["list-sessions", "-F", "#{session_attached}\t#{session_name}"]))
        if session == nil, call(["new-session", "-d", "-s", "main", "-c", home]).ok { session = "main" }
        guard let session else { return false }
        let pane = run(Notice.newTab(in: session, at: home, behind: behind)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard pane.hasPrefix("%") else { return false }
        for arguments in Notice.type(start, into: pane) { _ = run(arguments) }
        return true
    }

    /// How far a message got.
    public enum Typed {
        /// All of it, and Return.
        case sent
        /// None of it: the pane was not ready.
        case refused
        /// Some pieces are in the input and no Return was pressed: a retry would type them again.
        /// The first `files` attachments are in, and the words when `words` is true.
        case partial(files: Int, words: Bool)
    }

    /// Types a message into `pane`: each file's path pasted alone, then the words, then Return.
    /// The pieces go one by one, so Claude Code has taken a picture before the words arrive.
    /// `held` is checked before every piece. Each piece then goes in one tmux command that checks
    /// and types in the same step: only while the pane is in no mode of its own, still runs the
    /// program it ran at the start, and takes bracketed paste. So copy mode cannot take a key, and
    /// a shell left behind by Claude Code cannot take a Return.
    public static func say(_ text: String, files: [String] = [], to pane: String, of pid: Int32, while held: () -> Bool = { true }) -> Typed {
        guard let program = program(in: pane, of: pid) else { return .refused }
        let bracketed = reportsBracketedPaste(pane)
        let pieces = files + (text.isEmpty ? [] : [text])
        let commands = Notice.message(files: files.count, words: !text.isEmpty, to: pane)
        // A file's path and the space after it go together; the words go alone; then Return.
        var steps: [(piece: String?, commands: [[String]])] = []
        var next = 0
        for (index, piece) in pieces.enumerated() {
            let count = index < files.count ? 2 : 1
            steps.append((piece, Array(commands[next..<next + count])))
            next += count
        }
        steps.append((nil, [commands[next]]))
        for (index, step) in steps.enumerated() {
            let typed: Typed = index == 0 ? .refused : .partial(files: min(index, files.count), words: !text.isEmpty && index > files.count)
            let buffer = Notice.buffer(index)
            guard held(), let command = Notice.guarded(step.commands, in: pane, running: program, bracketed: bracketed && step.piece != nil)
            else { return typed }
            if let piece = step.piece {
                guard call(Notice.load(into: buffer), input: Data(piece.utf8)).ok else { return typed }
            }
            guard call(command).ok else {
                if step.piece != nil { _ = call(["delete-buffer", "-b", buffer]) }
                return typed
            }
        }
        return .sent
    }

    /// Pastes one piece into `pane` and presses nothing, guarded as `say`: only while the pane is in no mode of its
    /// own and still runs `program`. False when it was not typed.
    public static func paste(_ piece: String, to pane: String, running program: String) -> Bool {
        let buffer = Notice.buffer(0)
        let commands = [["paste-buffer", "-p", "-r", "-d", "-b", buffer, "-t", pane]]
        guard let command = Notice.guarded(commands, in: pane, running: program, bracketed: reportsBracketedPaste(pane)),
              call(Notice.load(into: buffer), input: Data(piece.utf8)).ok else { return false }
        guard call(command).ok else { _ = call(["delete-buffer", "-b", buffer]); return false }
        return true
    }

    /// Presses Return in `pane`, guarded as `paste`.
    public static func enter(in pane: String, running program: String) -> Bool {
        guard let command = Notice.guarded([Notice.enter(in: pane)], in: pane, running: program) else { return false }
        return call(command).ok
    }

    /// Presses Escape in `pane`, guarded as `paste`: Claude Code stops its turn.
    public static func escape(in pane: String, running program: String) -> Bool {
        guard let command = Notice.guarded([["send-keys", "-t", pane, "Escape"]], in: pane, running: program) else { return false }
        return call(command).ok
    }

    /// What `pane` shows, as plain text, or nil when tmux would not say.
    public static func text(of pane: String) -> String? {
        let shown = call(["capture-pane", "-p", "-t", pane])
        return shown.ok ? shown.output : nil
    }

    /// Whether `pane` takes keys itself: not while tmux's copy mode holds it.
    public static func takesKeys(_ pane: String) -> Bool {
        let mode = call(Notice.mode(of: pane))
        return mode.ok && mode.output.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
    }

    /// The program in front in `pane`, as tmux names it, but only when it is the process `pid`
    /// itself: a shell it was suspended into, or that it left, has another name.
    public static func program(in pane: String, of pid: Int32) -> String? {
        let shown = call(Notice.command(of: pane))
        let name = shown.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard shown.ok, !name.isEmpty, let process = Proc(pid) else { return nil }
        return name == process.name ? name : nil
    }

    /// The program in front in `pane` as tmux names it, which the guards compare: only while the pane's own process is
    /// still `pid`. A script's name and its interpreter's may differ, so this is tmux's word, not `/proc`'s.
    public static func front(in pane: String, of pid: Int32) -> String? {
        let shown = call(["display", "-p", "-t", pane, "#{pane_pid}\t#{pane_current_command}"])
        let parts = shown.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t")
        guard shown.ok, parts.count == 2, Int32(parts[0]) == pid, !parts[1].isEmpty else { return nil }
        return String(parts[1])
    }

    /// Whether this tmux says if a pane takes bracketed paste: `bracket_paste_flag` came in tmux 3.7,
    /// and an older one prints nothing for it. Then the flag is not checked; `paste-buffer -p` still brackets the paste when the program asks for it.
    private static func reportsBracketedPaste(_ pane: String) -> Bool {
        let shown = call(["display", "-p", "-t", pane, "#{bracket_paste_flag}"])
        return shown.ok && !shown.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Presses `key` in `pane`, only while it still runs `program` and no tmux mode holds it.
    public static func press(_ key: RemoteKey, in pane: String, running program: String) -> Bool {
        guard let command = Notice.guarded([Notice.press(key, in: pane)], in: pane, running: program) else { return false }
        return call(command).ok
    }

    /// What `pane` shows, colors and all, or nil when tmux would not say.
    public static func screen(of pane: String) -> String? {
        let shown = call(Notice.screen(of: pane))
        return shown.ok ? shown.output : nil
    }

    /// Whether `pane` on this tmux server still runs the process `pid` in
    /// front: the pane's own process is `pid` or one of its parents, and
    /// `pid` holds the terminal. A pane id alone could name another server's
    /// pane, or a shell that Claude Code left or was suspended into.
    public static func holds(pane: String, pid: Int32) -> Bool {
        guard let root = Int32(run(["display", "-p", "-t", pane, "#{pane_pid}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)), root > 1,
            let process = Proc(pid), process.group == process.front
        else { return false }
        var current = pid
        for _ in 0..<6 {
            if current == root { return true }
            guard current > 1, let parent = parent(of: current) else { return false }
            current = parent
        }
        return false
    }

    private static func parent(of pid: Int32) -> Int32? {
        Proc(pid)?.parent
    }

    /// Whether the pane is on screen: its window is the active one in an
    /// attached tmux session.
    public static func isActive(pane: String) -> Bool {
        run(["display", "-p", "-t", pane, "#{&&:#{window_active},#{session_attached}}"])
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// Each pane's tab title, which the status line keeps in `@cc_title`.
    public static func titles() -> [String: String] {
        let lines = run(["list-panes", "-a", "-F", "#{pane_id}\t#{@cc_title}"]).split(separator: "\n")
        return Dictionary(lines.compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }, uniquingKeysWith: { first, _ in first })
    }

    public static func run(_ arguments: [String]) -> String {
        call(arguments).output
    }

    /// Runs tmux, with `input` on its standard input, and says whether it
    /// succeeded.
    public static func call(_ arguments: [String], input: Data? = nil) -> (ok: Bool, output: String) {
        guard let tmux else { return (false, "") }
        #if os(Linux)
        // Foundation's Process on Linux can miss a short-lived child's end and wait for ever (seen in `kilo-tui`, whose
        // tmux client ends at once): the child is started and waited for here, with nothing in between.
        return spawn(tmux, (socket.map { ["-S", $0] } ?? []) + arguments, input: input)
        #else
        let process = Process()
        let output = Pipe()
        let stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: tmux)
        process.arguments = (socket.map { ["-S", $0] } ?? []) + arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        guard (try? process.run()) != nil else { return (false, "") }
        if let input {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self))
        #endif
    }

    #if os(Linux)
    /// Runs `path` with `arguments`, `input` on its standard input, and waits for it: its output, and whether it
    /// succeeded.
    /// Runs tmux with `arguments` in `environment` rather than this process's own, and waits for it: as `kilo-tui`
    /// starts its server, so the server and what it runs see only that environment.
    public static func call(_ arguments: [String], environment: [String: String]) -> Bool {
        guard let tmux else { return false }
        return spawn(tmux, (socket.map { ["-S", $0] } ?? []) + arguments, input: nil, environment: environment).ok
    }

    /// Runs the program at `path` in `environment`, and waits for it: its standard output, and whether it succeeded.
    /// Its errors go nowhere.
    public static func output(_ path: String, _ arguments: [String], environment: [String: String]) -> (ok: Bool, output: String) {
        spawn(path, arguments, input: nil, environment: environment)
    }

    private static func spawn(_ path: String, _ arguments: [String], input: Data?, environment: [String: String]? = nil) -> (ok: Bool, output: String) {
        var out: [Int32] = [0, 0], inp: [Int32] = [0, 0]
        guard pipe(&out) == 0 else { return (false, "") }
        guard pipe(&inp) == 0 else { close(out[0]); close(out[1]); return (false, "") }
        // Only the child's own copies stay open in it: the tmux server it may start keeps none of these.
        for fd in out + inp { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inp[0], 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { for arg in argv { free(arg) } }
        var pid: pid_t = 0
        let envp: [UnsafeMutablePointer<CChar>?]? = environment.map { $0.map { strdup("\($0.key)=\($0.value)") } + [nil] }
        defer { for entry in envp ?? [] { free(entry) } }
        let started = envp.map { posix_spawn(&pid, path, &actions, nil, argv, $0) } ?? posix_spawn(&pid, path, &actions, nil, argv, environ)
        close(inp[0]); close(out[1])
        guard started == 0 else { close(inp[1]); close(out[0]); return (false, "") }
        if let input {
            input.withUnsafeBytes { raw in
                var at = 0
                while at < raw.count {
                    let wrote = write(inp[1], raw.baseAddress! + at, raw.count - at)
                    if wrote < 0 { if errno == EINTR { continue }; break }
                    at += wrote
                }
            }
        }
        close(inp[1])
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let got = read(out[0], &buffer, buffer.count)
            if got < 0 { if errno == EINTR { continue }; break }
            if got == 0 { break }
            data.append(buffer, count: got)
        }
        close(out[0])
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 { if errno != EINTR { return (false, String(decoding: data, as: UTF8.self)) } }
        let exited = (status & 0x7f) == 0
        return (exited && ((status >> 8) & 0xff) == 0, String(decoding: data, as: UTF8.self))
    }
    #endif
}
