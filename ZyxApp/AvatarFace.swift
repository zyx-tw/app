import PhotosUI
import SwiftUI

/// Kilo's avatar, as kilod keeps it (`AvatarManifest`): read at launch and now and then, its stills kept on the
/// phone by the avatar's id, so a launch shows the last one at once. No avatar is the zyx mark.
@Observable @MainActor
final class AvatarModel {
    private(set) var avatar: RemoteAvatar
    /// Its stills and loops, cut and ready to draw.
    private(set) var set: AvatarSet = .empty
    var picking = false

    private static let key = "avatar"
    private static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("avatar")
    }

    init() {
        avatar = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(RemoteAvatar.self, from: $0) } ?? RemoteAvatar(id: nil, manifest: nil)
        let kept = avatar
        Task { await self.show(kept, Self.kept(kept)) }
    }

    func read(_ api: RemoteAPI) async {
        guard let now = try? await api.avatar(), now != avatar || (now.manifest != nil && set.stills.isEmpty) else { return }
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

    /// Every file of a new avatar, its stills and its loops, kept on the phone by its id; then it shows.
    private func take(_ now: RemoteAvatar, from api: RemoteAPI) async {
        var read: [String: Data] = [:]
        if let manifest = now.manifest, let id = now.id {
            let folder = Self.folder.appendingPathComponent(id)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in manifest.files {
                let file = folder.appendingPathComponent(name)
                if let kept = try? Data(contentsOf: file) { read[name] = kept; continue }
                guard let data = try? await api.avatarFile(name) else { continue }
                try? data.write(to: file)
                read[name] = data
            }
            // A still that could not be read leaves the old avatar on screen; a loop that could not, its still.
            guard Set(manifest.states.values.map(\.still)).isSubset(of: read.keys) else { return }
        }
        await show(now, read)
        UserDefaults.standard.set(try? JSONEncoder().encode(now), forKey: Self.key)
        // Only the one in use stays on the phone.
        for old in (try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? [] where old != now.id {
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(old))
        }
    }

    /// Cut and decoded off the main thread: a character's box is read from every frame.
    private func show(_ now: RemoteAvatar, _ files: [String: Data]) async {
        let made: AvatarSet = await Task.detached(priority: .userInitiated) {
            now.manifest.map { AvatarSet(manifest: $0, files: files) } ?? .empty
        }.value
        avatar = now
        set = made
    }

    private static func kept(_ avatar: RemoteAvatar) -> [String: Data] {
        guard let manifest = avatar.manifest, let id = avatar.id else { return [:] }
        var files: [String: Data] = [:]
        for name in manifest.files {
            if let data = try? Data(contentsOf: folder.appendingPathComponent(id).appendingPathComponent(name)) { files[name] = data }
        }
        return files
    }
}

/// Kilo's face in the state it is in (`KiloFace`).
struct AvatarView: View {
    let state: String
    let size: CGFloat
    @Environment(AvatarModel.self) private var model

    var body: some View {
        KiloFace(set: model.set, state: state, manifest: model.avatar.manifest, size: size)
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

/// The conversation fading out before it reaches Kilo at the top: hidden under the bar, the character and its name
/// pill, which hangs below the bar, then coming back over `headerFadeRun`. The system's soft edge alone stops at
/// the bar, and words under the pill stayed readable through it (12-10). Still: it draws once.
struct HeaderFade: View {
    var body: some View {
        GeometryReader { geometry in
            let hidden = geometry.safeAreaInsets.top + ChatMetrics.headerHang
            let whole = hidden + ChatMetrics.headerFadeRun
            let ground = Color(uiColor: .systemBackground)
            LinearGradient(stops: [.init(color: ground, location: 0), .init(color: ground, location: hidden / whole),
                                   .init(color: ground.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: whole)
                .offset(y: -geometry.safeAreaInsets.top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
