import Foundation

/// A session's conversation, read from the file Claude Code keeps at
/// `~/.claude/projects/<project>/<session id>.jsonl`. The format is Claude
/// Code's own and changes between versions, so this reads only what it
/// knows and skips the rest.
public enum Transcript {
    /// The last `limit` rows of the conversation.
    public static func messages(jsonl: Data, limit: Int = 200) -> [RemoteMessage] {
        var rows: [RemoteMessage] = []
        for line in jsonl.split(separator: UInt8(ascii: "\n")) {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            rows.append(contentsOf: Self.rows(record))
        }
        return Array(rows.suffix(limit))
    }

    /// The end of the file, from the first whole line in its last `bytes`.
    public static func tail(of file: URL, bytes: Int = 4 * 1024 * 1024) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        guard start > 0, let newline = data.firstIndex(of: UInt8(ascii: "\n")) else { return data }
        return data[data.index(after: newline)...]
    }

    /// The session's file under `projects`, whichever project it belongs to.
    public static func file(session: String, projects: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects")) -> URL? {
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appendingPathComponent("\(session).jsonl") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func rows(_ record: [String: Any]) -> [RemoteMessage] {
        guard let type = record["type"] as? String, type == "user" || type == "assistant",
              record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
              let id = record["uuid"] as? String,
              let message = record["message"] as? [String: Any]
        else { return [] }
        let role: RemoteMessage.Role = type == "user" ? .user : .assistant
        if let text = message["content"] as? String {
            return said(text, role: role, id: id).map { [$0] } ?? []
        }
        guard let blocks = message["content"] as? [[String: Any]] else { return [] }
        return blocks.enumerated().compactMap { index, block in
            let id = "\(id).\(index)"
            switch block["type"] as? String {
            case "text": return said(block["text"] as? String ?? "", role: role, id: id)
            case "image": return role == .user ? RemoteMessage(id: id, role: .user, text: "🖼️") : nil
            case "tool_use" where role == .assistant:
                return RemoteMessage(id: id, role: .tool, text: tool(block))
            default: return nil
            }
        }
    }

    /// The tags the harness opens its own notes with, in the person's turn.
    private static let harness = ["<system-reminder", "<command-name", "<command-message", "<command-args",
                                  "<local-command-", "<task-notification", "<cross-session-message",
                                  "<bash-input", "<bash-stdout", "<bash-stderr", "<user-prompt-submit-hook"]

    /// What a person or Claude said. Text that opens with one of the
    /// harness's tags is the harness talking, not the person.
    private static func said(_ text: String, role: RemoteMessage.Role, id: String) -> RemoteMessage? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !(role == .user && harness.contains { text.hasPrefix($0) }) else { return nil }
        return RemoteMessage(id: id, role: role, text: text)
    }

    /// The tool's name and the first line of what it was for.
    private static func tool(_ block: [String: Any]) -> String {
        let name = block["name"] as? String ?? "Tool"
        let input = block["input"] as? [String: Any] ?? [:]
        let about = ["description", "command", "file_path", "pattern", "query", "url", "skill", "prompt"]
            .lazy.compactMap { input[$0] as? String }.first
        guard let line = about?.split(whereSeparator: \.isNewline).first else { return name }
        return "\(name): \(line.prefix(120))"
    }
}
