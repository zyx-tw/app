import Foundation

/// The slash commands Claude Code would offer on this Mac: its own, the
/// person's skills and commands, and those of the plugins that are on.
/// Read from the folders Claude Code keeps under `~/.claude`.
public enum Commands {
    /// Claude Code's own commands that are worth typing from a phone.
    static let own = ["model", "effort", "usage", "context", "compact", "clear", "cost", "status", "mcp", "agents",
                      "memory", "permissions", "resume", "rename", "review", "init", "fast", "loop", "help"]

    public static func list(claude: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude"))
        -> [RemoteCommand] {
        var found = own.map { RemoteCommand(name: $0, about: "") }
        found += entries(under: claude, prefix: "")
        // Each installed plugin, unless the settings turn it off.
        let settings = object(claude.appendingPathComponent("settings.json"))
        let off = (settings["enabledPlugins"] as? [String: Any] ?? [:]).filter { $0.value as? Bool == false }.keys
        let installed = object(claude.appendingPathComponent("plugins/installed_plugins.json"))["plugins"] as? [String: Any] ?? [:]
        for (key, value) in installed.sorted(by: { $0.key < $1.key }) where !off.contains(key) {
            guard let plugin = key.split(separator: "@").first, isName(String(plugin)),
                  let path = ((value as? [[String: Any]])?.first)?["installPath"] as? String else { continue }
            let folder = URL(fileURLWithPath: path).standardizedFileURL
            // A plugin lives in Claude Code's own cache, wherever the file says it does.
            guard folder.path.hasPrefix(claude.appendingPathComponent("plugins").standardizedFileURL.path + "/") else { continue }
            found += entries(under: folder, prefix: "\(plugin):")
        }
        var seen = Set<String>()
        return Array(found.filter { seen.insert($0.name).inserted }.prefix(400))
    }

    /// The skills (`skills/<name>/SKILL.md`) and commands (`commands/<name>.md`) under `folder`.
    private static func entries(under folder: URL, prefix: String) -> [RemoteCommand] {
        let manager = FileManager.default
        var found: [RemoteCommand] = []
        let skills = (try? manager.contentsOfDirectory(atPath: folder.appendingPathComponent("skills").path)) ?? []
        for name in skills.sorted() where isName(name) {
            let file = folder.appendingPathComponent("skills/\(name)/SKILL.md")
            guard manager.fileExists(atPath: file.path) else { continue }
            found.append(RemoteCommand(name: prefix + name, about: about(file)))
        }
        let commands = (try? manager.contentsOfDirectory(atPath: folder.appendingPathComponent("commands").path)) ?? []
        for file in commands.sorted() where file.hasSuffix(".md") && isName(String(file.dropLast(3))) {
            found.append(RemoteCommand(name: prefix + file.dropLast(3), about: about(folder.appendingPathComponent("commands/\(file)"))))
        }
        return found
    }

    /// A name Claude Code would take after the slash: letters, digits, dashes.
    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// The `description:` in the file's front matter, cut to one short line.
    private static func about(_ file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
        guard head.hasPrefix("---") else { return "" }
        for line in head.split(whereSeparator: \.isNewline).dropFirst() {
            if line.hasPrefix("---") { break }
            guard line.hasPrefix("description:") else { continue }
            let words = line.dropFirst(12).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return String(words.filter { !$0.isNewline && $0 != "\u{1B}" }.prefix(90))
        }
        return ""
    }

    private static func object(_ file: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
