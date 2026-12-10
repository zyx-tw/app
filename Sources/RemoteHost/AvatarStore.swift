import Foundation
import ZyxKit

/// Kilo's avatar in use, kept in kilod's state folder (`avatar/`): its manifest and its files, one folder. A new
/// one is written beside it and moved in whole, so a reader sees the old one or the new one, never half.
public enum AvatarStore {
    static var folder: URL { Headless.state.appendingPathComponent("avatar") }
    static let lock = NSLock()

    /// The avatar in use; no manifest is the default look.
    public static func current() -> RemoteAvatar {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(AvatarManifest.self, from: data),
              let id = try? String(contentsOf: folder.appendingPathComponent("id"), encoding: .utf8)
        else { return RemoteAvatar(id: nil, manifest: nil) }
        return RemoteAvatar(id: id, manifest: manifest)
    }

    /// One file of the avatar in use, with its type; nil for a name its manifest does not give.
    public static func file(_ name: String) -> (Data, String)? {
        guard AvatarManifest.isFile(name), current().manifest?.files.contains(name) == true,
              let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        return (data, AvatarManifest.type(name))
    }

    /// Takes the avatar in a folder on this host (the avatar skill's): its manifest and the files it names, checked
    /// first. The reason when it cannot.
    public static func install(from path: String) -> Result<String, AvatarError> {
        let source = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"),
              let data = try? Data(contentsOf: source.appendingPathComponent("manifest.json")),
              var manifest = try? JSONDecoder().decode(AvatarManifest.self, from: data)
        else { return .failure(.init("no manifest.json that reads as an avatar in \(path)")) }
        var files: [String: Data] = [:]
        // The skill's loops, kept apart in its manifest: taken in under names of their own, a state with no loop yet.
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        for (state, path) in AvatarManifest.animated(raw) where manifest.states[state] != nil && manifest.states[state]?.loop == nil {
            let url = source.appendingPathComponent(path)
            let apng = url.deletingPathExtension().appendingPathExtension("apng")
            let picked = FileManager.default.fileExists(atPath: apng.path) ? apng : url
            let kind = picked.pathExtension.lowercased()
            guard ["apng", "webp"].contains(kind),
                  (try? FileManager.default.attributesOfItem(atPath: picked.path)[.type] as? FileAttributeType) == .typeRegular,
                  let bytes = try? Data(contentsOf: picked) else { continue }
            let name = "loop-\(state).\(kind)"
            files[name] = bytes
            manifest.states[state]?.loop = name
        }
        for name in manifest.files where AvatarManifest.isFile(name) {
            // A file, not a link to one elsewhere.
            let url = source.appendingPathComponent(name)
            guard let kind = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
                  kind == .typeRegular, let bytes = try? Data(contentsOf: url) else { continue }
            files[name] = bytes
        }
        if let problem = manifest.problem(sizes: files.mapValues(\.count)) { return .failure(.init(problem)) }
        return write(manifest, files)
    }

    /// Makes one photo the avatar: its idle still, every state falling back to it.
    public static func photo(_ data: Data) -> Result<String, AvatarError> {
        guard let name = AvatarPhoto.name(data) else { return .failure(.init("not a JPEG or PNG up to 2 MB")) }
        let manifest = AvatarManifest(background: "#000000", states: ["idle": .init(still: name)])
        return write(manifest, [name: data])
    }

    /// Back to the default look.
    @discardableResult
    public static func reset() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: folder)
        return !FileManager.default.fileExists(atPath: folder.path)
    }

    private static func write(_ manifest: AvatarManifest, _ files: [String: Data]) -> Result<String, AvatarError> {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let id = UUID().uuidString.lowercased()
        let next = Headless.state.appendingPathComponent("avatar-\(id)")
        do {
            try fm.createDirectory(at: next, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for (name, data) in files { try data.write(to: next.appendingPathComponent(name)) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(manifest).write(to: next.appendingPathComponent("manifest.json"))
            try Data(id.utf8).write(to: next.appendingPathComponent("id"))
            let old = Headless.state.appendingPathComponent("avatar-old-\(id)")
            if fm.fileExists(atPath: folder.path) { try fm.moveItem(at: folder, to: old) }
            try fm.moveItem(at: next, to: folder)
            try? fm.removeItem(at: old)
            return .success(id)
        } catch {
            try? fm.removeItem(at: next)
            return .failure(.init("could not keep it: \(error.localizedDescription)"))
        }
    }
}

public struct AvatarError: Error, Equatable {
    public let reason: String
    init(_ reason: String) { self.reason = reason }
}
