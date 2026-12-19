import SwiftUI

/// Kilo's avatar, as kilod keeps it (`AvatarManifest`): read at launch and now and then, its stills kept on the
/// phone by the avatar's id, so a launch shows the last one at once. No avatar is the zyx mark.
@Observable @MainActor
final class AvatarModel {
    private(set) var avatar: RemoteAvatar
    private(set) var stills: [String: UIImage] = [:]

    private static let key = "avatar"
    private static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("avatar")
    }

    init() {
        avatar = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(RemoteAvatar.self, from: $0) } ?? RemoteAvatar(id: nil, manifest: nil)
        stills = Self.kept(avatar)
    }

    /// The still for a state, nil for the default look or one not read yet.
    func still(_ state: String) -> UIImage? {
        avatar.manifest.flatMap { stills[$0.still(state)] }
    }

    func read(_ api: RemoteAPI) async {
        guard let now = try? await api.avatar(), now != avatar || stills.isEmpty else { return }
        await take(now, from: api)
    }

    private func take(_ now: RemoteAvatar, from api: RemoteAPI) async {
        var read: [String: UIImage] = [:]
        if let manifest = now.manifest, let id = now.id {
            let names = Set(manifest.states.values.map(\.still))
            let folder = Self.folder.appendingPathComponent(id)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in names {
                let file = folder.appendingPathComponent(name)
                let data: Data?
                if let kept = try? Data(contentsOf: file) { data = kept } else {
                    data = try? await api.avatarFile(name)
                    try? data?.write(to: file)
                }
                if let data, let image = UIImage(data: data) { read[name] = image }
            }
            // A still that could not be read leaves the old avatar on screen.
            guard read.count == names.count else { return }
        }
        avatar = now
        stills = read
        UserDefaults.standard.set(try? JSONEncoder().encode(now), forKey: Self.key)
        // Only the one in use stays on the phone.
        for old in (try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? [] where old != now.id {
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(old))
        }
    }

    private static func kept(_ avatar: RemoteAvatar) -> [String: UIImage] {
        guard let manifest = avatar.manifest, let id = avatar.id else { return [:] }
        var stills: [String: UIImage] = [:]
        for name in Set(manifest.states.values.map(\.still)) {
            if let image = UIImage(contentsOfFile: folder.appendingPathComponent(id).appendingPathComponent(name).path) {
                stills[name] = image
            }
        }
        return stills
    }
}

/// Kilo's face in the state it is in (`KiloFace`).
struct AvatarView: View {
    let state: String
    let size: CGFloat
    @Environment(AvatarModel.self) private var model

    var body: some View {
        KiloFace(still: model.still(state)?.cgImage, manifest: model.avatar.manifest, size: size)
    }
}
