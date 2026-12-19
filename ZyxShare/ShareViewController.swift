import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The share sheet's Kilo: what was shared, a line for the person's own words, and a Send button. The message goes to the
/// home conversation from here, as the person's own; when kilo is out of reach it waits in the outbox
/// (`ShareOutbox`) and the app sends it later. The person stays in the app they shared from.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.close = { [weak self] cancelled in
            guard let context = self?.extensionContext else { return }
            if cancelled {
                context.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            } else {
                context.completeRequest(returningItems: nil)
            }
        }
        let host = UIHostingController(rootView: ShareSheet(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task { await model.gather(providers) }
    }
}

/// What the sheet shows and does, from gathering the shared items to sending them.
@MainActor @Observable final class ShareModel {
    enum Stage: Equatable { case gathering, writing, sending, sent, queued, refused, failed }

    var stage = Stage.gathering
    /// The person's own words, before what was shared.
    var line = ""
    /// Links and texts that were shared, one a line.
    var words: [String] = []
    /// Small pictures of the photos, for the sheet.
    var thumbnails: [UIImage] = []
    /// The names of the other files.
    var names: [String] = []
    /// Items the message cannot carry: a kind kilod does not take, too large, unreadable, or past the most files.
    var left = 0
    var close: (Bool) -> Void = { _ in }

    private var staged: URL?
    private var files: [ShareOutbox.Message.File] = []

    var empty: Bool { words.isEmpty && files.isEmpty }

    /// Copies each item into a staged folder: a picture made a JPEG of at most 2000 px on its long side (ImageIO,
    /// which never decodes the whole picture, since an extension has little memory), another file as it is when
    /// kilod takes its kind, a link or a text as a line of words.
    func gather(_ providers: [NSItemProvider]) async {
        ShareOutbox.sweep()
        staged = ShareOutbox.stage()
        // No app group (a build signed without it): nothing can be kept, so the sheet says so rather than send nothing.
        guard staged != nil else {
            stage = .failed
            return
        }
        for provider in providers {
            if Self.isWords(provider) {
                if let text = await Self.words(from: provider), !words.contains(text) { words.append(text) }
                continue
            }
            guard let staged, files.count < RemoteGate.mostFiles,
                  let file = await Self.file(from: provider, into: staged, index: files.count) else {
                left += 1
                continue
            }
            files.append(file)
            if file.type == "image/jpeg", let small = Self.thumbnail(staged.appendingPathComponent(file.path)) {
                thumbnails.append(small)
            } else {
                names.append((file.path as NSString).lastPathComponent)
            }
        }
        stage = .writing
    }

    func cancel() {
        if let staged { try? FileManager.default.removeItem(at: staged) }
        close(true)
    }

    /// Puts the message in the outbox, then tries to send it at once. The sheet says which it was before it goes.
    func send() async {
        guard stage == .writing, !empty, let staged else { return }
        stage = .sending
        let typed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = ([typed] + words).filter { !$0.isEmpty }.joined(separator: "\n")
        let message = ShareOutbox.Message(id: UUID().uuidString.lowercased(), text: text, files: files)
        guard ShareOutbox.post(staged, message) != nil else {
            stage = .failed
            return
        }
        self.staged = nil
        // One quick try: the sheet must not hang while the tailnet is away. What does not go waits for the app.
        var flushed = ShareOutbox.Flushed(waiting: 1)
        if let kilo = KiloWire.kilo { flushed = await ShareOutbox.flush(through: kilo, timeout: 8) }
        stage = flushed.refused > 0 ? .refused : flushed.waiting > 0 ? .queued : .sent
        try? await Task.sleep(for: .seconds(stage == .sent ? 0.6 : 1.6))
        close(false)
    }

    /// Whether an item is words: a link, or a text that is no picture and no file (a note shares its text with a
    /// rich form of its own beside it, which is not a file to send).
    private static func isWords(_ provider: NSItemProvider) -> Bool {
        let has = { (type: UTType) in provider.hasItemConformingToTypeIdentifier(type.identifier) }
        if has(.image) || has(.fileURL) { return false }
        return has(.url) || provider.canLoadObject(ofClass: String.self)
    }

    /// A shared file, copied into the folder: a picture as a JPEG, another file under its own name when kilod
    /// takes its kind. Each in a folder of its own number, so two of one name both stay and each keeps its name.
    private static func file(from provider: NSItemProvider, into folder: URL, index: Int) async -> ShareOutbox.Message.File? {
        let picture = provider.registeredContentTypes.first { $0.conforms(to: .image) }
        guard let type = picture
                ?? provider.registeredContentTypes.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .text) })
                ?? provider.registeredContentTypes.first(where: { $0.conforms(to: .data) }) else { return nil }
        let suggested = provider.suggestedName
        let isPicture = picture != nil
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                guard let url else { return done.resume(returning: nil) }
                let given = (suggested.map { name in
                    (name as NSString).pathExtension.isEmpty ? name + "." + url.pathExtension : name
                } ?? url.lastPathComponent).replacingOccurrences(of: "/", with: "_")
                let number = folder.appendingPathComponent("\(index + 1)", isDirectory: true)
                guard (try? FileManager.default.createDirectory(at: number, withIntermediateDirectories: true)) != nil else {
                    return done.resume(returning: nil)
                }
                if isPicture {
                    let name = ((given as NSString).deletingPathExtension.isEmpty ? "照片" : (given as NSString).deletingPathExtension) + ".jpg"
                    guard let data = jpeg(url), data.count <= RemoteRequest.uploadLimit,
                          (try? data.write(to: number.appendingPathComponent(name))) != nil else { return done.resume(returning: nil) }
                    return done.resume(returning: .init(path: "\(index + 1)/\(name)", type: "image/jpeg"))
                }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
                let kind = RemoteGate.uploadType(ending: url.pathExtension)
                    ?? (UTType(filenameExtension: url.pathExtension)?.conforms(to: .text) == true ? "text/plain" : nil)
                guard let kind, size > 0, size <= RemoteRequest.uploadLimit,
                      (try? FileManager.default.copyItem(at: url, to: number.appendingPathComponent(given))) != nil else {
                    return done.resume(returning: nil)
                }
                done.resume(returning: .init(path: "\(index + 1)/\(given)", type: kind))
            }
        }
    }

    /// A picture as a JPEG no longer than 2000 px on its long side, turned the way it is shown.
    nonisolated static func jpeg(_ url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2000,
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    private static func thumbnail(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 240,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// A link as its address, or a text as it is.
    private static func words(from provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: URL.self) {
            let url: URL? = await withCheckedContinuation { done in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
            }
            if let url, !url.isFileURL { return url.absoluteString }
        }
        if provider.canLoadObject(ofClass: String.self) {
            let text: String? = await withCheckedContinuation { done in
                _ = provider.loadObject(ofClass: String.self) { text, _ in done.resume(returning: text) }
            }
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }
}

/// The sheet: what goes, the person's line, and a Send button.
struct ShareSheet: View {
    /// A photo's small picture: two rows of the field.
    static let thumbnail = Control.field * 2
    @Bindable var model: ShareModel
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            Group {
                switch model.stage {
                case .sent: status("已送出", symbol: "checkmark.circle.fill")
                case .queued: status("kilo 沒連上，下次打開 Kilo 時送出", symbol: "clock")
                case .refused: status("kilo 沒收下，已放進 Kilo 的輸入框", symbol: "exclamationmark.triangle")
                case .failed: status("沒存下來，請再分享一次", symbol: "exclamationmark.triangle")
                default: compose
                }
            }
            .navigationTitle("Kilo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.stage == .gathering || model.stage == .writing || model.stage == .failed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { model.cancel() }
                    }
                }
                if model.stage != .failed {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("送出") { Task { await model.send() } }
                            .disabled(model.stage != .writing || model.empty)
                    }
                }
            }
        }
    }

    private var compose: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.medium) {
                TextField("加一句話", text: $model.line, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($typing)
                if !model.thumbnails.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Space.small) {
                            ForEach(model.thumbnails.indices, id: \.self) { index in
                                Image(uiImage: model.thumbnails[index]).resizable().scaledToFill()
                                    .frame(width: ShareSheet.thumbnail, height: ShareSheet.thumbnail)
                                    .clipShape(.rect(cornerRadius: Corner.inner))
                                    .accessibilityIdentifier("share-thumbnail")
                            }
                        }
                    }
                }
                ForEach(model.names, id: \.self) { name in
                    Label(name, systemImage: "doc").lineLimit(1)
                }
                ForEach(model.words, id: \.self) { text in
                    Text(text).foregroundStyle(.secondary).lineLimit(4)
                }
                if model.left > 0 {
                    Text("\(model.left) 個項目不能傳").foregroundStyle(.secondary)
                }
                if model.stage == .gathering {
                    ProgressView()
                } else if model.empty {
                    Text("沒有可以傳的內容").foregroundStyle(.secondary)
                }
            }
            .padding(Space.edge)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { typing = true }
    }

    private func status(_ words: String, symbol: String) -> some View {
        VStack(spacing: Space.medium) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
            Text(words)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
