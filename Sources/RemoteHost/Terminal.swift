import Foundation
import ZyxKit

/// The tmux server that runs the Claude Code sessions: on the Mac, inside the terminal app; on a Linux host, alone.
public enum Terminal {
    private static let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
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
        let process = Process()
        let output = Pipe()
        let stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: tmux)
        process.arguments = arguments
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
    }
}
