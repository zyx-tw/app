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
        let root = claude.resolvingSymlinksInPath().path + "/"
        var found = own.map { RemoteCommand(name: $0, about: "") }
        // Every file opened for one answer counts, listed or not.
        var budget = 2 * most
        found += entries(under: claude, prefix: "", root: root, room: most - found.count, budget: &budget)
        // Each installed plugin, unless the settings turn it off.
        let settings = object(claude.appendingPathComponent("settings.json"), root: root)
        let off = (settings["enabledPlugins"] as? [String: Any] ?? [:]).filter { $0.value as? Bool == false }.keys
        let installed = object(claude.appendingPathComponent("plugins/installed_plugins.json"), root: root)["plugins"] as? [String: Any] ?? [:]
        for (key, value) in installed.sorted(by: { $0.key < $1.key }).prefix(most)
            where !off.contains(key) && found.count < most && budget > 0 {
            guard let plugin = key.split(separator: "@").first, isName(String(plugin)),
                  let path = ((value as? [[String: Any]])?.first)?["installPath"] as? String else { continue }
            // A plugin lives in Claude Code's own cache, wherever the file says it does, links followed.
            let folder = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard path.hasPrefix("/"), folder.path.hasPrefix(root + "plugins/") else { continue }
            found += entries(under: folder, prefix: "\(plugin):", root: root, room: most - found.count, budget: &budget)
        }
        var seen = Set<String>()
        return Array(found.filter { seen.insert($0.name).inserted }.prefix(most))
    }

    /// The most commands listed, and so the most files opened for one answer.
    static let most = 400

    /// The skills (`skills/<name>/SKILL.md`) and commands (`commands/<name>.md`) under `folder`,
    /// `room` of them at most, and so no more files opened than that.
    private static func entries(under folder: URL, prefix: String, root: String, room: Int,
                                budget: inout Int) -> [RemoteCommand] {
        var found: [RemoteCommand] = []
        for name in names(in: folder.appendingPathComponent("skills"), root: root)
            where isName(name) && found.count < room && budget > 0 {
            budget -= 1
            // A skill is listed only when its file could be read: a plain file inside the root.
            guard let head = head(of: folder.appendingPathComponent("skills/\(name)/SKILL.md"), root: root),
                  !hidden(head) else { continue }
            found.append(RemoteCommand(name: prefix + name, about: about(head)))
        }
        let commands = names(in: folder.appendingPathComponent("commands"), root: root) { $0.hasSuffix(".md") }
        for file in commands where isName(String(file.dropLast(3))) && found.count < room && budget > 0 {
            budget -= 1
            guard let head = head(of: folder.appendingPathComponent("commands/\(file)"), root: root) else { continue }
            found.append(RemoteCommand(name: prefix + file.dropLast(3), about: about(head)))
        }
        return found
    }

    /// The names in a folder that, links followed, sits inside `root`; the first `most` of them, sorted.
    private static func names(in folder: URL, root: String, keep: (String) -> Bool = { _ in true }) -> [String] {
        guard folder.resolvingSymlinksInPath().path.hasPrefix(root) else { return [] }
        let all = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Array(all.filter(keep).sorted().prefix(most))
    }

    /// The first `limit` bytes of a plain file that, links followed, still
    /// sits inside `root`. Opened without waiting, so a pipe left in its
    /// place cannot hold the reader; nil for anything else.
    private static func head(of file: URL, root: String, limit: Int = 4096) -> Data? {
        let descriptor = open(file.path, O_RDONLY | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        // Where the opened file really is, asked of the file itself, so a
        // link swapped in after a check of the path cannot lead outside.
        guard let path = openedPath(descriptor),
              URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(root) else { return nil }
        return (try? handle.read(upToCount: limit)) ?? Data()
    }

    /// The path of the file `descriptor` has open, asked of the system rather than taken from a name.
    private static func openedPath(_ descriptor: Int32) -> String? {
        #if canImport(Darwin)
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &path) == 0 else { return nil }
        return String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        return try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/fd/\(descriptor)")
        #endif
    }

    /// A name Claude Code would take after the slash: letters, digits, dashes, underscores.
    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Whether the front matter keeps the skill out of the slash menu.
    private static func hidden(_ head: Data) -> Bool {
        let lines = String(decoding: head, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.first?.hasPrefix("---") == true else { return false }
        return lines.dropFirst().prefix { !$0.hasPrefix("---") }.contains {
            !$0.hasPrefix(" ") && $0.replacingOccurrences(of: " ", with: "").lowercased() == "user-invocable:false"
        }
    }

    /// The `description:` in the front matter a file opens with, cut to one short line.
    private static func about(_ head: Data) -> String {
        let lines = String(decoding: head, as: UTF8.self).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first?.hasPrefix("---") == true else { return "" }
        for (index, line) in lines.enumerated().dropFirst() {
            if line.hasPrefix("---") { break }
            guard line.hasPrefix("description:") else { continue }
            var words = line.dropFirst(12).trimmingCharacters(in: .whitespaces)
            // A folded or literal value (">-", "|") keeps its words on the lines under it.
            if words.hasPrefix(">") || words.hasPrefix("|") {
                words = lines.dropFirst(index + 1).prefix { $0.hasPrefix(" ") }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            }
            words = words.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return String(words.filter { !$0.isNewline && $0 != "\u{1B}" }.prefix(90))
        }
        return ""
    }

    /// A JSON file of Claude Code's own, read up to 2 MB; empty when it is longer, missing or not a plain file.
    private static func object(_ file: URL, root: String) -> [String: Any] {
        let limit = 2 * 1024 * 1024
        guard let data = head(of: file, root: root, limit: limit + 1), data.count <= limit else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
