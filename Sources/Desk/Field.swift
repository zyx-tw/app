import AppKit
import SwiftUI
import ZyxKit

/// The keys the composer answers itself. Each says whether it took the key; a key not taken does what the text view
/// does with it (Shift+Return starts a new line, Up moves the caret).
struct FieldKeys {
    var send: () -> Bool
    var tab: () -> Bool
    var up: () -> Bool
    var down: () -> Bool
    var escape: () -> Bool
    var left: () -> Bool = { false }
    var right: () -> Bool = { false }
}

/// The composer's text: plain words, where each attachment's mark (`[image 2]`) shows as one badge. The caret steps
/// over a badge in one move, and one Backspace takes it out, with its attachment.
struct BadgeField: NSViewRepresentable {
    @Binding var text: String
    /// The height the words need, up to `lines` lines; past that the field scrolls.
    @Binding var height: CGFloat
    /// What is attached: each one's mark becomes a badge that copies as the picture or the file.
    let attached: [Attachment]
    let font: NSFont
    let editable: Bool
    var lines = 8
    let keys: FieldKeys

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = PlainTextView(frame: .zero)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = .zero
        view.drawsBackground = false
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.delegate = context.coordinator
        // Words still being composed (Chinese in an input method) are no change to the text yet, yet they take room.
        view.composing = { [weak coordinator = context.coordinator] in coordinator?.measure() }
        scroll.documentView = view
        context.coordinator.view = view
        // Focused with the caret at the end: becoming first responder must not select the badges, or typing replaces them.
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: view.textStorage?.length ?? 0, length: 0))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let view = coordinator.view else { return }
        view.isEditable = editable
        view.typingAttributes = [.font: font, .foregroundColor: NSColor.labelColor]
        if view.font != font { view.font = font }
        // Words changed from outside (a command picked, history, an attachment's mark): show them again.
        if !view.hasMarkedText(), Self.plain(view.textStorage) != text {
            view.textStorage?.setAttributedString(render(text))
            view.setSelectedRange(NSRange(location: view.textStorage?.length ?? 0, length: 0))
        }
        coordinator.measure()
    }

    /// The words, each known mark turned into a badge.
    func render(_ text: String) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let out = NSMutableAttributedString()
        var rest = Substring(text)
        while !rest.isEmpty {
            let found = attached.filter { !$0.tag.isEmpty }.compactMap { item in rest.range(of: item.tag).map { (item, $0) } }
                .min { $0.1.lowerBound < $1.1.lowerBound }
            guard let (item, range) = found else { out.append(NSAttributedString(string: String(rest), attributes: attributes)); break }
            out.append(NSAttributedString(string: String(rest[..<range.lowerBound]), attributes: attributes))
            let badge = NSMutableAttributedString(attachment: Badge(tag: item.tag, kind: item.kind, font: font))
            badge.addAttributes(attributes, range: NSRange(location: 0, length: badge.length))
            out.append(badge)
            rest = rest[range.upperBound...]
        }
        return out
    }

    /// The words as the draft holds them: each badge back as its mark.
    static func plain(_ storage: NSTextStorage?) -> String {
        guard let storage else { return "" }
        var out = ""
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let badge = value as? Badge { out += badge.tag }
            else { out += (storage.string as NSString).substring(with: range) }
        }
        return out
    }

    /// The height the words in `view` take, marked words still being composed too, from 1 line up to `lines`.
    @MainActor static func height(of view: NSTextView, font: NSFont, lines: Int) -> CGFloat? {
        guard let manager = view.layoutManager, let container = view.textContainer else { return nil }
        manager.ensureLayout(for: container)
        let line = manager.defaultLineHeight(for: font)
        let used = max(manager.usedRect(for: container).height, line)
        return min(used, line * CGFloat(lines)).rounded(.up)
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BadgeField
        weak var view: NSTextView?

        init(_ parent: BadgeField) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            let words = BadgeField.plain(view.textStorage)
            if words != parent.text { parent.text = words }
            measure()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
                return parent.keys.send()
            case #selector(NSResponder.insertTab(_:)): return parent.keys.tab()
            case #selector(NSResponder.moveUp(_:)): return parent.keys.up()
            case #selector(NSResponder.moveDown(_:)): return parent.keys.down()
            case #selector(NSResponder.cancelOperation(_:)): return parent.keys.escape()
            case #selector(NSResponder.moveLeft(_:)): return parent.keys.left()
            case #selector(NSResponder.moveRight(_:)): return parent.keys.right()
            default: return false
            }
        }

        func measure() {
            guard let view, let height = BadgeField.height(of: view, font: parent.font, lines: parent.lines) else { return }
            if abs(parent.height - height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = height }
            }
        }
    }
}

/// Text pasted into the composer comes in plain; pictures and files are taken before this, by the key monitor.
/// Copying badges copies what they stand for: the picture itself, the file itself.
final class PlainTextView: NSTextView {
    /// Called as words are composed in an input method, before they are committed: `textDidChange` is not.
    var composing: (() -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        composing?()
    }

    override func unmarkText() {
        super.unmarkText()
        composing?()
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard let storage = textStorage, range.length > 0 else { return super.copy(sender) }
        var objects: [NSPasteboardWriting] = []
        var words = false
        storage.enumerateAttribute(.attachment, in: range) { value, part, _ in
            guard let badge = value as? Badge else {
                words = words || !(storage.string as NSString).substring(with: part).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                return
            }
            switch badge.kind {
            case .picture(_, let data): if let image = NSImage(data: data) { objects.append(image) }
            case .file(let url): objects.append(url as NSURL)
            }
        }
        guard !objects.isEmpty else { return super.copy(sender) }
        // Words beside the badges go along as text; badges alone copy as just the pictures and files.
        if words {
            let sub = NSTextStorage(attributedString: storage.attributedSubstring(from: range))
            objects.insert(BadgeField.plain(sub) as NSString, at: 0)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(objects)
    }

    override func cut(_ sender: Any?) {
        copy(sender)
        let range = selectedRange()
        if range.length > 0, shouldChangeText(in: range, replacementString: "") {
            textStorage?.replaceCharacters(in: range, with: "")
            didChangeText()
        }
    }
}

/// An attachment's mark in the words: `[image 2]` reads "圖片2" in the accent color, in the words' own font, one unit
/// for the caret and for delete. Drawn as an attachment so it stays one character, with the words' own box, so a
/// line with a mark is as tall as one without.
final class Badge: NSTextAttachment {
    let tag: String
    let kind: Attachment.Kind

    init(tag: String, kind: Attachment.Kind, font: NSFont) {
        self.tag = tag
        self.kind = kind
        super.init(data: nil, ofType: nil)
        let picture = Self.picture(PictureMarks.shown(String(tag.dropFirst().dropLast())), font: font)
        image = picture
        bounds = CGRect(x: 0, y: font.descender, width: picture.size.width, height: picture.size.height)
    }

    /// `label` in the accent color, the send button's own, in `font`, as tall as a line of it from its descender.
    static func picture(_ label: String, font: NSFont) -> NSImage {
        let words = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.controlAccentColor])
        let size = NSSize(width: ceil(words.size().width), height: ceil(font.ascender - font.descender))
        return NSImage(size: size, flipped: false) { _ in
            words.draw(at: NSPoint(x: 0, y: -font.descender))
            return true
        }
    }

    required init?(coder: NSCoder) { fatalError("Badge is not archived") }
}
