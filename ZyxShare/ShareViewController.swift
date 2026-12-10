import UIKit
import UniformTypeIdentifiers

/// The share sheet's Kilo: no screen of its own. It copies what was shared into the inbox, brings the app forward,
/// and the app puts it in the field of the conversation with Kilo, for the person to add a line and send.
final class ShareViewController: UIViewController {
    private var started = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task { @MainActor in
            let kept = await keep()
            // The open comes first: the extension's host may end it at `completeRequest`.
            if kept { open(ShareInbox.url) }
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    /// Copies each shared item into a new folder of the inbox: a file as it is (a picture is made small by the app,
    /// not here, where memory is tight), a link or a text as a line of words.
    private func keep() async -> Bool {
        guard let inbox = ShareInbox.folder else { return false }
        let folder = inbox.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var lines: [String] = []
        var files: [String] = []
        for provider in providers {
            if Self.isWords(provider) {
                if let words = await Self.words(from: provider), !lines.contains(words) { lines.append(words) }
            } else if let name = await Self.file(from: provider, into: folder, index: files.count) {
                files.append(name)
            }
        }
        let share = ShareInbox.Share(text: lines.joined(separator: "\n"), files: files)
        guard !share.text.isEmpty || !share.files.isEmpty, let data = try? JSONEncoder().encode(share),
              (try? data.write(to: folder.appendingPathComponent(ShareInbox.manifest), options: .atomic)) != nil else {
            try? FileManager.default.removeItem(at: folder)
            return false
        }
        return true
    }

    /// Whether an item is words: a link, or a text that is no picture and no file (a note shares its text with a
    /// rich form of its own beside it, which is not a file to send).
    private static func isWords(_ provider: NSItemProvider) -> Bool {
        let has = { (type: UTType) in provider.hasItemConformingToTypeIdentifier(type.identifier) }
        if has(.image) || has(.fileURL) { return false }
        return has(.url) || provider.canLoadObject(ofClass: String.self)
    }

    /// A shared file, copied into the folder under its own name.
    private static func file(from provider: NSItemProvider, into folder: URL, index: Int) async -> String? {
        guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .text) })
                ?? provider.registeredContentTypes.first(where: { $0.conforms(to: .data) }) else { return nil }
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                guard let url else { return done.resume(returning: nil) }
                let given = provider.suggestedName.map { name in
                    (name as NSString).pathExtension.isEmpty ? name + "." + url.pathExtension : name
                } ?? url.lastPathComponent
                // Each in a folder of its own number, so two of one name both stay and each keeps its name.
                let name = "\(index + 1)/" + given.replacingOccurrences(of: "/", with: "_")
                let target = folder.appendingPathComponent(name)
                let ok = (try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil
                    && (try? FileManager.default.copyItem(at: url, to: target)) != nil
                done.resume(returning: ok ? name : nil)
            }
        }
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
            return text?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        return nil
    }

    /// Brings the app forward. A share extension has no `open` of its own (`extensionContext.open` is for widgets),
    /// so this asks the application found up the responder chain. Should that ever stop working, the inbox waits:
    /// the app takes it the next time it comes to the front.
    private func open(_ url: URL) {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var next: UIResponder? = self
        while let responder = next {
            if let app = responder as? UIApplication, app.responds(to: selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(app.method(for: selector), to: Open.self)
                open(app, selector, url as NSURL, NSDictionary(), nil)
                return
            }
            next = responder.next
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
