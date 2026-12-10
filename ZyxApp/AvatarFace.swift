import PhotosUI
import SwiftUI

/// Kilo's avatar, as kilod keeps it (`AvatarManifest`): read at launch and now and then, its stills kept on the
/// phone by the avatar's id, so a launch shows the last one at once. No avatar is the zyx mark.
@Observable @MainActor
final class AvatarModel {
    private(set) var avatar: RemoteAvatar
    private(set) var stills: [String: UIImage] = [:]
    var picking = false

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

    /// A photo the person picked: its middle square, 1024 points wide, as a JPEG.
    func set(_ image: UIImage, _ api: RemoteAPI) async -> Bool {
        let side = min(image.size.width, image.size.height)
        let crop = CGRect(x: (image.size.width - side) / 2, y: (image.size.height - side) / 2, width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let square = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 1024), format: format).image { _ in
            image.draw(in: CGRect(x: -crop.minX * 1024 / side, y: -crop.minY * 1024 / side,
                                  width: image.size.width * 1024 / side, height: image.size.height * 1024 / side))
        }
        guard let jpeg = square.jpegData(compressionQuality: 0.85), let now = try? await api.setAvatar(jpeg) else { return false }
        await take(now, from: api)
        return true
    }

    func reset(_ api: RemoteAPI) async {
        guard let now = try? await api.resetAvatar() else { return }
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

/// Kilo's face in the state it is in. A character is drawn as it is, with no background, plate or mask of the
/// app's own: its bundle brings its transparency. With no avatar it is the zyx mark in a black circle.
struct AvatarView: View {
    let state: String
    let size: CGFloat
    @Environment(AvatarModel.self) private var model

    var body: some View {
        Group {
            if let still = model.still(state) {
                Image(uiImage: still).resizable().scaledToFit()
            } else {
                ZStack {
                    Circle().fill(.black)
                    ZyxMark().fill(.white).padding(size * 0.24)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Kilo at the top of its conversation, as Dot sits in ChatGPT: the character bigger than the buttons beside it,
/// centered on their line, its name in a glass pill just under it and over its base. It floats over the
/// conversation, which blurs under it. A leaf of its own: a change of face or state redraws it alone.
struct KiloHeader: View {
    let state: String
    let tap: () -> Void

    var body: some View {
        Button(action: tap) {
            VStack(spacing: -ChatMetrics.headerOverlap) {
                AvatarView(state: state, size: ChatMetrics.headerFace)
                Text("Kilo")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, Space.medium)
                    .padding(.vertical, Space.tight)
                    .glassEffect(.regular, in: .capsule)
            }
            // The character's middle on the buttons' line; the name hangs below it.
            .frame(height: ChatMetrics.send, alignment: .top)
            .offset(y: (ChatMetrics.send - ChatMetrics.headerFace) / 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Kilo 的頭像")
    }
}

/// Kilo's look, opened from the name at the top of the conversation: a photo from the library, or back to the zyx
/// mark. A new character is a message to Kilo, not a control here.
struct AvatarSheet: View {
    let api: RemoteAPI
    @Environment(AvatarModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var busy = false

    var body: some View {
        VStack(spacing: Space.section) {
            AvatarView(state: "idle", size: 160)
                .overlay { if busy { ProgressView() } }
            VStack(spacing: Space.medium) {
                PhotosPicker(selection: $item, matching: .images) {
                    Text("從照片選").frame(maxWidth: .infinity, minHeight: Control.field)
                }
                .buttonStyle(.glassProminent)
                if model.avatar.manifest != nil {
                    Button("恢復預設") { Task { busy = true; await model.reset(api); busy = false } }
                        .buttonStyle(.glass)
                }
            }
            .disabled(busy)
        }
        .padding(Space.edge)
        .presentationDetents([.medium])
        .onChange(of: item) {
            guard let item else { return }
            Task {
                busy = true
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
                   await model.set(image, api) {
                    dismiss()
                }
                busy = false
                self.item = nil
            }
        }
    }
}
