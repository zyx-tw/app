import Foundation
import ZyxKit

/// The models Claude Code offers and the account's usage limits, read from Claude Code itself: a `claude -p` that
/// answers two control requests and is stopped, so nothing is sent to a model. Kept for a minute.
enum Account {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: (at: Date, account: RemoteAccount)?

    private static let claude = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude").path,
        "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
    ].first { FileManager.default.isExecutableFile(atPath: $0) }

    /// The account as last read, read again when it is older than a minute; nil when Claude Code did not answer.
    static func read() -> RemoteAccount? {
        lock.lock()
        if let kept, Date().timeIntervalSince(kept.at) < 60 { lock.unlock(); return kept.account }
        lock.unlock()
        guard let account = ask() else { return nil }
        lock.lock()
        kept = (Date(), account)
        lock.unlock()
        return account
    }

    private static func ask() -> RemoteAccount? {
        guard let claude else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claude)
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                             "--no-session-persistence"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        defer { if process.isRunning { process.terminate() } }
        for request in ["list_models", "get_usage"] {
            try? input.fileHandleForWriting.write(contentsOf: Data((StreamInput.control(id: request, request) + "\n").utf8))
        }
        // The answers, by request; whatever else Claude Code writes is passed over.
        var answers: [String: JSON] = [:]
        var buffer = Data()
        let deadline = Date().addingTimeInterval(20)
        let reader = output.fileHandleForReading
        while answers.count < 2, Date() < deadline, process.isRunning {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<end]
                buffer.removeSubrange(buffer.startIndex...end)
                guard let json = try? JSONDecoder().decode(JSON.self, from: line),
                      json["type"]?.string == "control_response", let response = json["response"],
                      let id = response["request_id"]?.string, response["subtype"]?.string == "success" else { continue }
                answers[id] = response["response"]
            }
        }
        guard answers["list_models"] != nil else { return nil }
        return RemoteAccount(models: answers["list_models"], usage: answers["get_usage"])
    }
}
