import AppKit
import SwiftUI
import ZyxKit

/// The terminal that runs tmux with the Claude Code sessions.
enum Terminal {
    static let bundle = "com.mitchellh.ghostty"
    private static let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Selects the pane's tmux window and pane, then brings the terminal to
    /// the front.
    static func focus(pane: String?) {
        if let pane {
            for arguments in Notice.jump(to: pane) { _ = run(arguments) }
        }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.activate()
    }

    /// Opens a new tab in the tmux session the person has attached, starts
    /// Claude Code in it, and brings the terminal to the front. The island
    /// lists the session once Claude Code writes its session file.
    /// `front` is false when the phone asks: nobody is at the Mac.
    @discardableResult
    static func newSession(front: Bool = true) -> Bool {
        guard let session = Notice.home(sessions: run(["list-sessions", "-F", "#{session_attached}\t#{session_name}"]))
        else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let pane = run(Notice.newTab(in: session, at: home, behind: !front)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard pane.hasPrefix("%") else { return false }
        for arguments in Notice.type("claude", into: pane) { _ = run(arguments) }
        if front { NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.activate() }
        return true
    }

    /// Pastes `text` into the pane as one bracketed paste, then presses
    /// Return: what the person would type there. The text reaches tmux on
    /// its standard input, never through a shell or a command line. False
    /// when tmux refused a step; Return is not pressed after a failed paste.
    static func say(_ text: String, files: [String] = [], to pane: String, while held: () -> Bool = { true }) -> Bool {
        // Each file's path is pasted alone, then the words, then one Return.
        // The pane is checked again before every step: a session that left
        // in between would hand the rest to the shell under it.
        for path in files {
            guard held(), paste(path, with: Notice.attach(to: pane)) else { return false }
        }
        if !text.isEmpty {
            guard held(), paste(text, with: [Notice.say(to: pane)[0]]) else { return false }
        }
        return held() && call(Notice.enter(in: pane)).ok
    }

    /// Whether `pane` takes keys itself: not while tmux's copy mode holds it.
    static func takesKeys(_ pane: String) -> Bool {
        let mode = call(Notice.mode(of: pane))
        return mode.ok && mode.output.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
    }

    private static func paste(_ text: String, with commands: [[String]]) -> Bool {
        guard call(Notice.load, input: Data(text.utf8)).ok else { return false }
        for arguments in commands {
            guard call(arguments).ok else {
                _ = call(["delete-buffer", "-b", Notice.buffer])
                return false
            }
        }
        return true
    }

    /// Presses `key` in `pane`.
    static func press(_ key: RemoteKey, in pane: String) -> Bool {
        call(Notice.press(key, in: pane)).ok
    }

    /// What `pane` shows, colors and all, or nil when tmux would not say.
    static func screen(of pane: String) -> String? {
        let shown = call(Notice.screen(of: pane))
        return shown.ok ? shown.output : nil
    }

    /// Whether `pane` on this tmux server still runs the process `pid` in
    /// front: the pane's own process is `pid` or one of its parents, and
    /// `pid` holds the terminal. A pane id alone could name another server's
    /// pane, or a shell that Claude Code left or was suspended into.
    static func holds(pane: String, pid: Int32) -> Bool {
        guard let root = Int32(run(["display", "-p", "-t", pane, "#{pane_pid}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)), root > 1,
            let process = info(of: pid), process.kp_eproc.e_pgid == process.kp_eproc.e_tpgid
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
        info(of: pid)?.kp_eproc.e_ppid
    }

    private static func info(of pid: Int32) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    /// Whether the pane is on screen: its window is the active one in an
    /// attached tmux session.
    static func isActive(pane: String) -> Bool {
        run(["display", "-p", "-t", pane, "#{&&:#{window_active},#{session_attached}}"])
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// Each pane's tab title, which the status line keeps in `@cc_title`.
    static func titles() -> [String: String] {
        let lines = run(["list-panes", "-a", "-F", "#{pane_id}\t#{@cc_title}"]).split(separator: "\n")
        return Dictionary(lines.compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }, uniquingKeysWith: { first, _ in first })
    }

    static func run(_ arguments: [String]) -> String {
        call(arguments).output
    }

    /// Runs tmux, with `input` on its standard input, and says whether it
    /// succeeded.
    static func call(_ arguments: [String], input: Data? = nil) -> (ok: Bool, output: String) {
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
