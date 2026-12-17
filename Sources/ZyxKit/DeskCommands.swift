import Foundation

/// A slash command as Claude Code lists it: its name, one line on what it does, and what may follow it.
public struct SlashCommand: Equatable, Sendable, Identifiable {
    public let name: String
    public let description: String
    public let hint: String
    public var id: String { name }

    public init(name: String, description: String = "", hint: String = "") {
        self.name = name
        self.description = description
        self.hint = hint
    }

    /// The commands in the answer to `initialize`, with what each does.
    public static func list(from response: JSON) -> [SlashCommand] {
        (response["commands"]?.array ?? []).compactMap {
            guard let name = $0["name"]?.string else { return nil }
            return SlashCommand(name: name, description: $0["description"]?.string ?? "", hint: $0["argumentHint"]?.string ?? "")
        }
    }

    /// The skills in the answer to `get_skills_dialog`, by the short name a person types.
    public static func skills(from response: JSON) -> [SlashCommand] {
        (response["skills"]?.array ?? []).compactMap {
            guard $0["state"]?.string != "off",
                  let name = $0["handles"]?["unqualified_name"]?.string ?? $0["name"]?.string else { return nil }
            return SlashCommand(name: name, description: $0["description"]?.string ?? "")
        }
    }
}

/// What Desk does with a slash command. Claude Code's headless mode, which Desk drives, runs only some of them;
/// the ones it keeps to its terminal screens Desk draws itself, does at once, or hands to a terminal.
public enum DeskCommand {
    public enum Action: Equatable, Sendable {
        /// A panel Desk draws, from what Claude Code reports through its control requests.
        case panel(Panel)
        /// Something Desk does at once, with what follows the command.
        case local(Local)
        /// A control request with no fields; its answer shows as a note in the conversation.
        case control(String)
        /// A sign-in or a claude.ai page: a terminal on the session's machine runs Claude Code with this command.
        case terminal
        /// Nothing to do in a window, and why.
        case unavailable(String)
    }

    public enum Panel: String, CaseIterable, Sendable {
        case help, status, skills, hooks, memory, permissions, mcp, model, plugins, marketplaces
        case resume, diff, tasks, rewind, releaseNotes, feedback, theme, usage, effort
    }

    public enum Local: String, Sendable {
        case copy, export, exit, restart, fork, btw, cd, addDir
    }

    /// Desk's own commands, with the line Desk shows when Claude Code gives none.
    public static let table: [String: (action: Action, about: String)] = [
        "help": (.panel(.help), "Show help and available commands"),
        "keybindings": (.panel(.help), "Show Desk's keyboard shortcuts"),
        "status": (.panel(.status), "Show version, account, model, MCP servers, and setup warnings"),
        "skills": (.panel(.skills), "List available skills"),
        "hooks": (.panel(.hooks), "View hook configurations for tool events"),
        "memory": (.panel(.memory), "Edit CLAUDE.md files and memory settings"),
        "permissions": (.panel(.permissions), "Manage allow and deny tool permission rules"),
        "mcp": (.panel(.mcp), "Manage MCP servers"),
        "model": (.panel(.model), "Switch model"),
        "plan": (.unavailable("Plan mode cannot be turned on from outside Claude Code's interactive mode, which kilod runs."), "Turn on plan mode or view the plan"),
        "plugin": (.panel(.plugins), "Manage Claude Code plugins"),
        "plugins": (.panel(.plugins), "Manage Claude Code plugins"),
        "marketplace": (.panel(.marketplaces), "Manage plugin marketplaces"),
        "resume": (.panel(.resume), "Resume a previous session"),
        "diff": (.panel(.diff), "Show uncommitted changes"),
        "tasks": (.panel(.tasks), "View and manage this session's background work"),
        "rewind": (.panel(.rewind), "Restore earlier code, conversation, or both"),
        "release-notes": (.panel(.releaseNotes), "View release notes"),
        "feedback": (.panel(.feedback), "Send feedback to Anthropic or report a bug"),
        "bug": (.panel(.feedback), "Report a bug"),
        "theme": (.panel(.theme), "Change the theme"),
        "effort": (.panel(.effort), "Set how hard Claude thinks"),
        "usage": (.panel(.usage), "Show plan limits and what uses them"),
        "copy": (.local(.copy), "Copy the last response to clipboard (/copy 2 for the one before)"),
        "export": (.local(.export), "Export this session to a file"),
        "exit": (.local(.exit), "Close this tab"),
        "restart": (.local(.restart), "Restart Claude Code and keep this session"),
        "fork": (.local(.fork), "Copy this conversation into a new tab and keep working here"),
        "branch": (.local(.fork), "Create a branch of the current conversation in a new tab"),
        "btw": (.local(.btw), "Ask a side question without interrupting Claude"),
        "cd": (.local(.cd), "Move this session to a new working directory"),
        "add-dir": (.local(.addDir), "Add a working directory"),
        "reload-plugins": (.control("reload_plugins"), "Activate pending plugin changes in the current session"),
        "reload-skills": (.control("reload_skills"), "Pick up skills added or changed on disk"),
        "login": (.terminal, "Sign in with your Anthropic account"),
        "logout": (.terminal, "Sign out from your Anthropic account"),
        "upgrade": (.terminal, "Upgrade your plan"),
        "privacy-settings": (.terminal, "View and update your privacy settings"),
        "passes": (.terminal, "Share a free week of Claude Code with friends"),
        "rate-limit-options": (.terminal, "Manage usage limits and upgrade options"),
        "mobile": (.terminal, "Show QR code to download the Claude mobile app"),
        "install-github-app": (.terminal, "Set up Claude GitHub Actions for a repository"),
        "install-slack-app": (.terminal, "Install the Claude Slack app"),
        "web-setup": (.terminal, "Set up cloud sessions with your GitHub account"),
        "remote-env": (.terminal, "Choose the default environment for cloud agents"),
        "remote-control": (.terminal, "Control this session from your phone or claude.ai/code"),
        "teleport": (.terminal, "Resume a cloud session here"),
        "chrome": (.terminal, "Open Claude in Chrome settings"),
        "design-login": (.terminal, "Authorize design-system access with your claude.ai account"),
        "artifacts": (.terminal, "Browse your published and shared artifacts"),
        "stickers": (.terminal, "Check Claude Code sticker availability"),
        "sandbox": (.terminal, "Configure the sandbox"),
        "doctor": (.terminal, "Health-check your setup"),
        "ide": (.terminal, "Manage IDE integrations"),
        "radio": (.terminal, "Listen to Claude FM lo-fi radio"),
        "voice": (.terminal, "Toggle voice mode"),
        "powerup": (.terminal, "Learn Claude Code features in short lessons"),
        "workflows": (.terminal, "Browse running and completed workflows"),
        "send-to-project": (.terminal, "Send this session's work to a Claude Project"),
        "autofix-pr": (.terminal, "Monitor and autofix any issues with the current PR"),
        "subtask": (.terminal, "Send a subagent off with your full context"),
        "ship": (.terminal, "Open a pull request if there is none, review it here, then watch it"),
        "steward": (.terminal, "Watch your open pull request in this session and fix what comes up"),
        "terminal-setup": (.unavailable("Desk already takes Shift+Return for a new line."), "Set up Shift+Enter for newline"),
        "tui": (.unavailable("Desk draws its own window; the terminal renderer does not apply."), "Set the terminal UI renderer"),
        "scroll-speed": (.unavailable("Desk scrolls at the speed set in System Settings."), "Adjust mouse wheel scroll speed"),
        "statusline": (.unavailable("Desk shows the session's state in its tabs; there is no status line."), "Set up the status line"),
        "color": (.unavailable("Desk's composer takes the system accent color."), "Set the prompt bar color"),
        "focus": (.unavailable("Desk shows the conversation as bubbles; tools and thinking fold by default."), "Toggle focus view"),
        "background": (.unavailable("Each tab is its own session: open a new tab with ⌘T and leave this one working."),
                       "Send this session to the background"),
    ]

    /// What Desk does with the command, or nil to send it to Claude Code as it is.
    public static func action(_ name: String) -> Action? {
        table[name]?.action
    }

    /// The command name and what follows it, for a line that starts with "/".
    public static func split(_ line: String) -> (name: String, argument: String)? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/"), text.count > 1 else { return nil }
        let body = text.dropFirst()
        guard let space = body.firstIndex(where: \.isWhitespace) else { return (String(body), "") }
        return (String(body[..<space]), body[space...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Every command the composer offers: Claude Code's, then its skills by their short names, then Desk's own,
    /// each name once, with a line on what it does.
    public static func catalog(_ claude: [SlashCommand], skills: [SlashCommand] = []) -> [SlashCommand] {
        var seen = Set<String>()
        var all: [SlashCommand] = []
        for command in claude where !command.name.hasPrefix("__") && command.name != "workflow-launch-exec" {
            guard seen.insert(command.name).inserted else { continue }
            let about = command.description.isEmpty ? table[command.name]?.about ?? "" : command.description
            all.append(SlashCommand(name: command.name, description: about, hint: command.hint))
        }
        for skill in skills where seen.insert(skill.name).inserted { all.append(skill) }
        for name in table.keys.sorted() where seen.insert(name).inserted {
            all.append(SlashCommand(name: name, description: table[name]!.about))
        }
        return all
    }
}

/// How Desk names a file it copied to the session's machine, in the message it sends with it.
public enum AttachedFiles {
    public static let prefix = "Attached file: "

    /// The message: a line for each file's path there, then the words.
    public static func message(_ text: String, paths: [String]) -> String {
        (paths.map { prefix + $0 } + (text.isEmpty ? [] : [text])).joined(separator: "\n\n")
    }

    /// A message read back: the names of the files it carried, and the words alone.
    public static func split(_ message: String) -> (files: [String], text: String) {
        var files: [String] = []
        var rest = Substring(message)
        while rest.hasPrefix(prefix) {
            let line = rest.prefix { $0 != "\n" }
            files.append(String(line.dropFirst(prefix.count).split(separator: "/").last ?? ""))
            rest = rest.dropFirst(line.count).drop { $0 == "\n" }
        }
        return (files, String(rest))
    }
}
