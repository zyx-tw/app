import Foundation

/// A Claude Code session that finished a turn, as the Stop hook reports it
/// with `zyx://done?pane=%16&title=…&message=…&active=0`.
public struct Notice: Equatable, Sendable {
    /// The tmux pane the session runs in, such as `%16`.
    public let pane: String
    /// The session name, or "Claude Code" when the session has none yet.
    public let title: String
    /// The first line of Claude's last reply.
    public let message: String
    /// Whether the pane's tmux window was the one on screen.
    public let active: Bool

    public init(pane: String, title: String, message: String, active: Bool) {
        self.pane = pane
        self.title = title
        self.message = message
        self.active = active
    }

    public init?(url: URL) {
        guard url.scheme == "zyx", url.host == "done",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
        guard let pane = query["pane"], pane.hasPrefix("%"), pane.dropFirst().allSatisfy(\.isNumber),
              pane.count > 1
        else { return nil }
        self.pane = pane
        let title = query["title", default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title.isEmpty ? "Claude Code" : title
        message = query["message", default: ""]
            .split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        active = query["active"] == "1"
    }

    /// Whether to show it: not when its window is on screen in the terminal
    /// the person is looking at.
    public func worthShowing(terminalInFront: Bool) -> Bool {
        !(active && terminalInFront)
    }

    /// The tmux commands that bring its pane on screen.
    public var jump: [[String]] { Self.jump(to: pane) }

    /// The tmux commands that bring `pane` on screen.
    public static func jump(to pane: String) -> [[String]] {
        [["select-window", "-t", pane], ["select-pane", "-t", pane]]
    }

    /// The tmux session a new tab goes to, from the output of
    /// `list-sessions -F "#{session_attached}\t#{session_name}"`: the
    /// attached one, else the first.
    public static func home(sessions: String) -> String? {
        let rows = sessions.split(separator: "\n").compactMap { line -> (attached: Bool, name: String)? in
            let parts = line.split(separator: "\t", maxSplits: 1)
            return parts.count == 2 ? (parts[0] != "0", String(parts[1])) : nil
        }
        return (rows.first { $0.attached } ?? rows.first)?.name
    }

    /// The tmux command that opens a new tab in `session` at `directory` and
    /// prints its pane.
    /// `behind` leaves the tab the person is on in front, for a tab opened from afar.
    public static func newTab(in session: String, at directory: String, behind: Bool = false) -> [String] {
        ["new-window"] + (behind ? ["-d"] : []) + ["-t", "=\(session):", "-c", directory, "-P", "-F", "#{pane_id}"]
    }

    /// The buffer a message waits in between the two commands below.
    public static let buffer = "zyx-remote"

    /// The tmux command that presses Return in `pane`.
    public static func enter(in pane: String) -> [String] {
        ["send-keys", "-t", pane, "Enter"]
    }

    /// The tmux command that presses `key` in `pane`.
    public static func press(_ key: RemoteKey, in pane: String) -> [String] {
        ["send-keys", "-t", pane, key.tmux]
    }

    /// The buffer that holds the `index`th piece of one message: each file's path, then the words.
    public static func buffer(_ index: Int) -> String { "\(buffer)-\(index)" }

    /// The tmux command that reads a piece of a message into `buffer`.
    public static func load(into buffer: String) -> [String] { ["load-buffer", "-b", buffer, "-"] }

    /// The tmux commands that type a whole message into `pane`: each file's path pasted alone
    /// with a space after it (Claude Code takes a picture's path pasted alone as the picture
    /// itself), then the words as one bracketed paste, so their line breaks stay inside one
    /// message, then Return. tmux reads each piece into its buffer as bytes, with no parsing. Every piece waits in its own buffer,
    /// numbered in that order; `words` says whether the last buffer holds words.
    public static func message(files: Int, words: Bool, to pane: String) -> [[String]] {
        var commands: [[String]] = []
        for index in 0..<files {
            commands.append(["paste-buffer", "-p", "-r", "-d", "-b", buffer(index), "-t", pane])
            commands.append(["send-keys", "-t", pane, "-l", " "])
        }
        if words { commands.append(["paste-buffer", "-p", "-r", "-d", "-b", buffer(files), "-t", pane]) }
        commands.append(enter(in: pane))
        return commands
    }

    /// The tmux command that prints the program in front in `pane`, as `guarded` compares it.
    public static func command(of pane: String) -> [String] {
        ["display", "-p", "-t", pane, "#{pane_current_command}"]
    }

    /// One tmux command that runs `commands` in `pane` only if, at that moment, the pane is in no
    /// mode of tmux's own, still runs `program` in front, and, with `bracketed`, takes bracketed
    /// paste. tmux checks and acts in one step, so nothing can change in between: a check and a
    /// key sent in 2 calls left room for copy mode to take the key, or for the shell to take a
    /// Return after Claude Code left. Otherwise the command fails, so the caller hears that
    /// nothing was sent. Nil for a pane, a program or an argument that cannot be quoted safely.
    public static func guarded(_ commands: [[String]], in pane: String, running program: String, bracketed: Bool = false) -> [String]? {
        guard pane.range(of: "^%[0-9]+\\z", options: .regularExpression) != nil,
              program.range(of: "^[A-Za-z0-9._+-]+\\z", options: .regularExpression) != nil,
              !commands.isEmpty
        else { return nil }
        var parts: [String] = []
        for command in commands {
            // Each argument goes in single quotes, which tmux reads with no escapes inside.
            guard !command.isEmpty, command.allSatisfy({ !$0.contains("'") && !$0.contains("\n") && !$0.contains("\r") }) else { return nil }
            parts.append(command.map { "'\($0)'" }.joined(separator: " "))
        }
        // Also no input turned off (it would take nothing and still succeed), and no synchronized
        // panes (the keys would go to every pane in the window).
        var condition = "#{&&:#{&&:#{==:#{pane_in_mode},0},#{==:#{pane_current_command},\(program)}},"
            + "#{&&:#{==:#{pane_input_off},0},#{==:#{synchronize-panes},0}}}"
        if bracketed { condition = "#{&&:\(condition),#{==:#{bracket_paste_flag},1}}" }
        // A pane id tmux never gives: the command fails, and so the whole call does.
        return ["if-shell", "-F", "-t", pane, condition, parts.joined(separator: " ; "), "select-pane -t %999999999"]
    }

    /// The tmux command that prints 1 when `pane` is in a tmux mode of its
    /// own, such as copy mode, which would take the keys for itself.
    public static func mode(of pane: String) -> [String] {
        ["display", "-p", "-t", pane, "#{pane_in_mode}"]
    }

    /// The tmux command that leaves the mode `pane` is in, such as copy mode.
    public static func leaveMode(of pane: String) -> [String] {
        ["send-keys", "-t", pane, "-X", "cancel"]
    }

    /// The tmux command that prints what `pane` shows.
    public static func screen(of pane: String) -> [String] {
        ["capture-pane", "-p", "-e", "-t", pane]
    }

    /// The tmux command that types `command` into `pane` and runs it, so the
    /// person's shell aliases apply and the shell stays when it exits.
    public static func type(_ command: String, into pane: String) -> [[String]] {
        [["send-keys", "-t", pane, "-l", command], ["send-keys", "-t", pane, "Enter"]]
    }
}
