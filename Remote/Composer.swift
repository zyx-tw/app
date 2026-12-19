import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The message field: a text view, so that a picture pasted from the
/// keyboard or the menu arrives as a picture. It grows to `ComposerField.lines` lines, then scrolls inside.
struct PasteField: UIViewRepresentable {
    @Binding var text: String
    @Binding var typing: Bool
    let pasted: (UIImage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.backgroundColor = .clear
        field.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        field.textContainer.lineFragmentPadding = 0
        // Always on: turned on only once the words outgrew the field (inside `sizeThatFits`), a text view filled from
        // outside the keyboard (voice, a share, a kept draft) stayed at its first line and took no drag (#353).
        field.isScrollEnabled = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.image.identifier, UTType.plainText.identifier])
        field.accessibilityLabel = "傳訊息"
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.pasted = pasted
        // Set from outside (a reply was picked): the keyboard comes up for the words.
        if typing, field.window != nil, !field.isFirstResponder { DispatchQueue.main.async { field.becomeFirstResponder() } }
        if field.text != text {
            field.text = text
            // Words from outside end where the caret goes: show that line once the field has its new height.
            DispatchQueue.main.async { field.showCaret() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView field: Field, context: Context) -> CGSize? {
        let width = proposal.width ?? 200
        let fit = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let inset = field.textContainerInset.top + field.textContainerInset.bottom
        let height = ComposerField.height(words: fit - inset, line: field.font?.lineHeight ?? 20, inset: inset)
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PasteField
        init(_ parent: PasteField) { self.parent = parent }
        func textViewDidChange(_ field: UITextView) { parent.text = field.text }
        func textViewDidBeginEditing(_ field: UITextView) { parent.typing = true }
        // The keyboard may still hold the last word when the field lets go (a picker opens, the screen
        // closes): what the field shows then is the draft.
        func textViewDidEndEditing(_ field: UITextView) {
            parent.typing = false
            if parent.text != field.text { parent.text = field.text }
        }
    }

    /// Set when the app is called up to type (the Action button, Siri, a share): a field that reaches a window before
    /// then takes the keyboard. A time, not a notification or a one-shot flag, so a cold launch keeps it until the
    /// field is there, and a conversation that opens again right after (the home conversation read anew) still gets it.
    @MainActor static var focusUntil: Date?
    @MainActor static var focusNext: Bool { focusUntil.map { $0 > .now } ?? false }
    @MainActor static func focusSoon() { focusUntil = .now.addingTimeInterval(3) }

    final class Field: UITextView {
        var pasted: ((UIImage) -> Void)?

        /// Scrolls the caret's line into sight with the field's room below it, as typing leaves it: the system's
        /// `scrollRangeToVisible` stops with the line on the edge.
        func showCaret() {
            guard let end = selectedTextRange?.end else { return }
            layoutIfNeeded()
            let caret = caretRect(for: end)
            scrollRectToVisible(caret.insetBy(dx: 0, dy: -textContainerInset.bottom), animated: false)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, PasteField.focusNext else { return }
            DispatchQueue.main.async { self.becomeFirstResponder() }
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if UIPasteboard.general.hasImages, let image = UIPasteboard.general.image {
                pasted?(image)
            } else {
                super.paste(sender)
            }
        }

        override func paste(itemProviders: [NSItemProvider]) {
            let pictures = itemProviders.filter { $0.canLoadObject(ofClass: UIImage.self) }
            guard !pictures.isEmpty else { return super.paste(itemProviders: itemProviders) }
            for provider in pictures {
                _ = provider.loadObject(ofClass: UIImage.self) { [weak self] image, _ in
                    guard let image = image as? UIImage else { return }
                    DispatchQueue.main.async { self?.pasted?(image) }
                }
            }
        }
    }
}

/// A file waiting to go with the next message.
struct Attachment: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let data: Data
    let type: String
    var preview: UIImage?

    init(name: String, data: Data, type: String) {
        self.name = name
        self.data = data
        self.type = type
    }

    /// A picture as a JPEG no longer than 2000 points on its long side.
    init?(image: UIImage) {
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 2000 / max(longest, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = small.jpegData(compressionQuality: 0.8), data.count <= RemoteRequest.uploadLimit else { return nil }
        self.init(name: "照片", data: data, type: "image/jpeg")
        preview = small
    }
}

/// A file going with the next message, as tall as the add button beside it.
struct AttachmentChip: View {
    let file: Attachment
    var busy = false
    let remove: () -> Void

    var body: some View {
        Group {
            if let preview = file.preview {
                Image(uiImage: preview).resizable().scaledToFill().frame(width: Control.field, height: Control.field)
            } else {
                Label(file.name, systemImage: "doc").font(.footnote).lineLimit(1)
                    .padding(.horizontal, Space.medium).frame(height: Control.field).frame(maxWidth: 160)
            }
        }
        .background(.fill.tertiary)
        .clipShape(.rect(cornerRadius: Corner.inner))
        // While the message goes, each file turns until the Mac has it.
        .overlay { if busy { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.35)).clipShape(.rect(cornerRadius: Corner.inner)) } }
        .overlay(alignment: .topTrailing) {
            if !busy {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6)).font(.caption)
                }
                .offset(x: Space.hairline * 2, y: -Space.hairline * 2)
                .accessibilityLabel("移除 \(file.name)")
            }
        }
    }

    /// The place of a photo still being read.
    struct Reading: View {
        var body: some View {
            ProgressView()
                .frame(width: Control.field, height: Control.field)
                .background(.fill.tertiary)
                .clipShape(.rect(cornerRadius: Corner.inner))
        }
    }
}

/// What was typed and attached in each conversation. The words outlast the app; the files last while it runs.
@MainActor enum Drafts {
    static var files: [String: [Attachment]] = [:]
    private static let key = "drafts"

    static func text(for conversation: String) -> String {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[conversation] ?? ""
    }

    static func keep(text: String, for conversation: String) {
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[conversation] = text.isEmpty ? nil : text
        UserDefaults.standard.set(all, forKey: key)
    }
}

/// Words the person sent that did not go, by conversation, kept until they go or are deleted: closing the app
/// does not lose them. Words only: a file that did not go is in the field's attachments while the app runs.
@MainActor enum Unsent {
    private static let key = "unsent"

    private static var all: [String: [[String]]] {
        get { (UserDefaults.standard.dictionary(forKey: key) as? [String: [[String]]]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Each as its pending id, words and the time it was first sent (nil when kept before the time was), oldest
    /// first: it comes back where it was sent, not at the end.
    static func read(for conversation: String) -> [(id: String, text: String, at: Double?)] {
        (all[conversation] ?? []).compactMap { $0.count >= 2 ? ($0[0], $0[1], $0.count > 2 ? Double($0[2]) : nil) : nil }
    }

    static func keep(_ id: String, text: String, at: Double, for conversation: String) {
        var list = all[conversation] ?? []
        guard !list.contains(where: { $0.first == id }) else { return }
        list.append([id, text, String(at)])
        all[conversation] = list
    }

    static func drop(_ id: String, for conversation: String) {
        let list = (all[conversation] ?? []).filter { $0.first != id }
        all[conversation] = list.isEmpty ? nil : list
    }
}

/// The latest read of each conversation, on disk, so opening it shows the conversation at once.
enum ChatCache {
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("conversations", isDirectory: true)

    private static func file(for conversation: String) -> URL {
        // The machine's name and the session id, as a file name.
        folder.appendingPathComponent(Data(conversation.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_") + ".json")
    }

    static func read(for conversation: String) -> RemoteHistory? {
        (try? Data(contentsOf: file(for: conversation))).flatMap { try? JSONDecoder().decode(RemoteHistory.self, from: $0) }
    }

    /// One queue, so the writes land in the order the reads came back: an older one never overwrites a newer.
    private static let writes = DispatchQueue(label: "tw.zyx.app.conversations", qos: .utility)

    static func keep(_ history: RemoteHistory, for conversation: String) {
        let target = file(for: conversation)
        writes.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(history).write(to: target, options: .atomic)
        }
    }
}
