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
        // The summary Claude Code writes when it compacts is its own note, not the person's words.
        if record["isCompactSummary"] as? Bool == true { return [RemoteMessage(id: id, role: .note, text: "compact")] }
        let role: RemoteMessage.Role = type == "user" ? .user : .assistant
        if let text = message["content"] as? String {
            return said(text, role: role, id: id).map { [$0] } ?? []
        }
        guard let blocks = message["content"] as? [[String: Any]] else { return [] }
        return blocks.enumerated().flatMap { index, block -> [RemoteMessage] in
            let id = "\(id).\(index)"
            switch block["type"] as? String {
            case "text": return said(block["text"] as? String ?? "", role: role, id: id).map { [$0] } ?? []
            case "image": return role == .user ? [RemoteMessage(id: id, role: .user, text: "", image: true)] : []
            case "tool_use" where role == .assistant:
                // The pictures Claude sent the person show as pictures.
                let sent = pictures(block).map { RemoteMessage(id: "\(id).\($0.offset)", role: .assistant, text: "", image: true) }
                return sent.isEmpty ? [RemoteMessage(id: id, role: .tool, text: tool(block))] : sent
            default: return []
            }
        }
    }

    /// The picture formats a phone shows.
    private static let formats = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                                  "webp": "image/webp", "heic": "image/heic"]

    /// The picture files a `SendUserFile` call sent, with their place among its files.
    private static func pictures(_ block: [String: Any]) -> [(offset: Int, path: String)] {
        guard block["name"] as? String == "SendUserFile",
              let files = (block["input"] as? [String: Any])?["files"] as? [String] else { return [] }
        return files.enumerated().filter { formats[URL(fileURLWithPath: $0.element).pathExtension.lowercased()] != nil }
            .map { ($0.offset, $0.element) }
    }

    /// The most a picture may weigh.
    public static let heaviest = 12 * 1024 * 1024

    /// The picture a row shows, with its type: one the person pasted, kept
    /// in the transcript itself, or a file Claude sent them. The file's
    /// path comes from the transcript, never from whoever asks.
    public static func image(jsonl: Data, row: String) -> (type: String, data: Data)? {
        let parts = row.split(separator: ".").map(String.init)
        guard parts.count >= 2, let index = Int(parts[1]) else { return nil }
        let needle = Data(parts[0].utf8)
        for line in jsonl.split(separator: UInt8(ascii: "\n")) where line.range(of: needle) != nil {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  record["uuid"] as? String == parts[0],
                  let type = record["type"] as? String, type == "user" || type == "assistant",
                  record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
                  let blocks = (record["message"] as? [String: Any])?["content"] as? [[String: Any]],
                  blocks.indices.contains(index) else { continue }
            let block = blocks[index]
            if parts.count == 2, type == "user", block["type"] as? String == "image", let source = block["source"] as? [String: Any],
               let type = source["media_type"] as? String, formats.values.contains(type),
               let data = (source["data"] as? String).flatMap({ Data(base64Encoded: $0) }), data.count <= heaviest {
                return (type, data)
            }
            if parts.count == 3, type == "assistant", block["type"] as? String == "tool_use",
               let place = Int(parts[2]), let file = pictures(block).first(where: { $0.offset == place }) {
                guard let format = formats[URL(fileURLWithPath: file.path).pathExtension.lowercased()],
                      let data = regular(file.path) else { return nil }
                return (format, data)
            }
            return nil
        }
        return nil
    }

    /// A regular file's bytes, read from the one handle that was checked,
    /// so a link swapped in after the check is never followed.
    private static func regular(_ path: String) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= heaviest else { return nil }
        return try? handle.readToEnd()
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
