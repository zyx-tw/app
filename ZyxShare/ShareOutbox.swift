import Foundation

/// What the share sheet's Kilo sent and kilod has not taken yet, in the app group both the app and the extension
/// read: one folder per message, its files as `ShareInbox` lays them out (each in a numbered folder under its own
/// name) and `send.json` written last, so a folder without it is not ready. The extension sends at once; what does
/// not go waits here, and the app sends it when it comes to the front or is woken (`ShareSender`). Each message has
/// its own id from the start, so one sent twice (the answer lost, the app and the extension both at it) is taken
/// once by kilod. A message kilod refuses goes to the inbox, into the home conversation's field, for the person.
enum ShareOutbox {
    static let manifest = "send.json"

    /// One message: the id kilod keeps it by, the words, and its files with the type each is uploaded as.
    struct Message: Codable, Equatable {
        struct File: Codable, Equatable {
            /// The path in the message's folder, `<n>/<name>`.
            var path: String
            var type: String
        }
        var id: String
        var text: String
        var files: [File]
    }

    /// How a flush ended: how many went, how many kilod refused (now in the inbox), and how many still wait.
    struct Flushed: Equatable {
        var sent = 0
        var refused = 0
        var waiting = 0
    }

    static var folder: URL? { group(named: "Outbox") }
    /// Where the extension writes a message's files while the person still writes its words.
    static var staging: URL? { group(named: "Staging") }

    private static func group(named name: String) -> URL? {
        ShareInbox.root?.appendingPathComponent(name, isDirectory: true)
    }

    /// A new folder for one message's files, named so that the outbox keeps the order they were sent in.
    static func stage() -> URL? {
        guard let staging else { return nil }
        let folder = staging.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.lowercased())",
                                                   isDirectory: true)
        return (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil ? folder : nil
    }

    /// Puts a staged folder in the outbox with its message: `send.json` first, then one move, so the outbox never
    /// holds half a message. Returns the folder's place in the outbox.
    static func post(_ staged: URL, _ message: Message) -> URL? {
        guard let outbox = folder, let data = try? JSONEncoder().encode(message),
              (try? FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)) != nil,
              (try? data.write(to: staged.appendingPathComponent(manifest), options: .atomic)) != nil else { return nil }
        let target = outbox.appendingPathComponent(staged.lastPathComponent, isDirectory: true)
        return (try? FileManager.default.moveItem(at: staged, to: target)) != nil ? target : nil
    }

    /// Every ready message, oldest first.
    static func ready() -> [(folder: URL, message: Message)] {
        guard let outbox = folder,
              let folders = try? FileManager.default.contentsOfDirectory(at: outbox, includingPropertiesForKeys: nil) else { return [] }
        return folders.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(manifest)),
                  let message = try? JSONDecoder().decode(Message.self, from: data) else { return nil }
            return (folder, message)
        }
    }

    /// Staged folders the extension left behind (it was ended before the person sent or cancelled), older than an hour.
    static func sweep() {
        guard let staging, let folders = try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for folder in folders {
            let made = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if Date().timeIntervalSince(made) > 3600 { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// Sends every ready message to the home conversation, in order, and stops at the first that cannot go now
    /// (kilod out of reach, or the conversation waiting on a dialog), so none overtakes another.
    static func flush(through wire: KiloWire, timeout: Double = 20) async -> Flushed {
        var flushed = Flushed()
        let waiting = ready()
        guard !waiting.isEmpty else { return flushed }
        guard let home = await home(wire, timeout: timeout) else {
            flushed.waiting = waiting.count
            return flushed
        }
        for (folder, message) in waiting {
            switch await send(message, from: folder, to: home, through: wire, timeout: timeout) {
            case .sent:
                try? FileManager.default.removeItem(at: folder)
                flushed.sent += 1
            case .refused:
                handOver(folder, message)
                flushed.refused += 1
            case .later:
                flushed.waiting = waiting.count - flushed.sent - flushed.refused
                return flushed
            }
        }
        return flushed
    }

    private enum Outcome { case sent, refused, later }

    private static func home(_ wire: KiloWire, timeout: Double) async -> String? {
        guard let (status, data) = try? await wire.exchange(wire.request("GET", "home", payload: nil), timeout: timeout),
              status == 200 else { return nil }
        return (try? JSONDecoder().decode(RemoteSession.self, from: data))?.id
    }

    /// Uploads the files, then sends the message with its id. kilod's 400 is a refusal that sending again will not
    /// change; anything else may go later.
    private static func send(_ message: Message, from folder: URL, to session: String, through wire: KiloWire,
                             timeout: Double) async -> Outcome {
        var names: [String] = []
        for file in message.files {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file.path)) else { return .refused }
            guard let (status, answer) = try? await wire.exchange(
                wire.request("POST", "sessions/\(session)/files", payload: data, type: file.type), timeout: timeout) else { return .later }
            guard status == 200 else { return status == 400 ? .refused : .later }
            guard let name = (try? JSONDecoder().decode(RemoteFile.self, from: answer))?.name else { return .later }
            names.append(name)
        }
        let body = RemoteSend(text: message.text, files: names.isEmpty ? nil : names, id: message.id)
        guard let payload = try? JSONEncoder().encode(body),
              let (status, _) = try? await wire.exchange(wire.request("POST", "sessions/\(session)/messages", payload: payload),
                                                         timeout: timeout) else { return .later }
        return status == 200 ? .sent : status == 400 ? .refused : .later
    }

    /// A refused message goes to the inbox as a share, so the app puts its words and files in the field.
    private static func handOver(_ folder: URL, _ message: Message) {
        let share = ShareInbox.Share(text: message.text, files: message.files.map(\.path))
        guard let inbox = ShareInbox.folder, let data = try? JSONEncoder().encode(share),
              (try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)) != nil else {
            try? FileManager.default.removeItem(at: folder)
            return
        }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(manifest))
        try? data.write(to: folder.appendingPathComponent(ShareInbox.manifest), options: .atomic)
        if (try? FileManager.default.moveItem(at: folder, to: inbox.appendingPathComponent(folder.lastPathComponent))) == nil {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
