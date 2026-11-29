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

    /// The tmux command that reads a message from its standard input into
    /// the buffer: tmux takes the bytes as they are, with no parsing.
    public static let load = ["load-buffer", "-b", buffer, "-"]

    /// The tmux commands that paste the buffer into `pane` as one bracketed
    /// paste, so its line breaks stay inside one message, then send it.
    public static func say(to pane: String) -> [[String]] {
        [["paste-buffer", "-p", "-r", "-d", "-b", buffer, "-t", pane],
         ["send-keys", "-t", pane, "Enter"]]
    }

    /// The tmux commands that paste the buffer, a file's path, into `pane`
    /// and type a space after it. Claude Code takes a picture's path pasted
    /// alone as the picture itself.
    public static func attach(to pane: String) -> [[String]] {
        [["paste-buffer", "-p", "-r", "-d", "-b", buffer, "-t", pane],
         ["send-keys", "-t", pane, "-l", " "]]
    }

    /// The tmux command that presses Return in `pane`.
    public static func enter(in pane: String) -> [String] {
        ["send-keys", "-t", pane, "Enter"]
    }

    /// The tmux command that presses `key` in `pane`.
    public static func press(_ key: RemoteKey, in pane: String) -> [String] {
        ["send-keys", "-t", pane, key.tmux]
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

    /// What a pane shows, without the blank space a wide terminal pads it with.
    public static func tidy(screen: String) -> String {
        var lines = screen.components(separatedBy: "\n").map { line -> String in
            var line = Substring(line)
            while line.last?.isWhitespace == true { line.removeLast() }
            return String(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        return lines.suffix(120).joined(separator: "\n")
    }

    /// The tmux command that types `command` into `pane` and runs it, so the
    /// person's shell aliases apply and the shell stays when it exits.
    public static func type(_ command: String, into pane: String) -> [[String]] {
        [["send-keys", "-t", pane, "-l", command], ["send-keys", "-t", pane, "Enter"]]
    }
}
