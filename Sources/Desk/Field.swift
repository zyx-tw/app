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
            guard let view, let manager = view.layoutManager, let container = view.textContainer else { return }
            manager.ensureLayout(for: container)
            let line = manager.defaultLineHeight(for: parent.font)
            let used = max(manager.usedRect(for: container).height, line)
            let height = min(used, line * CGFloat(parent.lines)).rounded(.up)
            if abs(parent.height - height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = height }
            }
        }
    }
}

/// Text pasted into the composer comes in plain; pictures and files are taken before this, by the key monitor.
/// Copying badges copies what they stand for: the picture itself, the file itself.
final class PlainTextView: NSTextView {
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

/// An attachment's mark drawn as a badge in the words: `[image 2]` reads "image 2" on a tinted capsule.
final class Badge: NSTextAttachment {
    let tag: String
    let kind: Attachment.Kind

    init(tag: String, kind: Attachment.Kind, font: NSFont) {
        self.tag = tag
        self.kind = kind
        super.init(data: nil, ofType: nil)
        let picture = Self.picture(String(tag.dropFirst().dropLast()), font: font)
        image = picture
        bounds = CGRect(x: 0, y: Self.offset(font), width: picture.size.width, height: picture.size.height)
    }

    /// The badge itself: `label` in white on a capsule of the accent color, the send button's own color. The field
    /// and the sent message draw this same picture at `offset`.
    static func picture(_ label: String, font: NSFont) -> NSImage {
        let small = NSFont.systemFont(ofSize: font.pointSize * 0.62, weight: .semibold)
        let words = NSAttributedString(string: label, attributes: [.font: small, .foregroundColor: NSColor.white])
        let size = NSSize(width: ceil(words.size().width) + 12, height: height(font))
        return NSImage(size: size, flipped: false) { rect in
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let text = words.size()
            words.draw(at: NSPoint(x: (rect.width - text.width) / 2, y: (rect.height - text.height) / 2))
            return true
        }
    }

    /// As tall as the capitals and 2 points more: its middle is the middle of the words beside it, and a line with a
    /// badge is no taller than one without.
    static func height(_ font: NSFont) -> CGFloat { (font.capHeight + 2).rounded() }

    /// Where the badge sits from the baseline: its middle on the middle of the font's CJK glyphs, which sit lower
    /// than the capitals in a CJK font, so a badge sits with the words beside it, whatever their script.
    static func offset(_ font: NSFont) -> CGFloat {
        BadgeFit.offset(height: height(font), middle: middle(font))
    }

    nonisolated(unsafe) private static var middles: [String: CGFloat] = [:]

    /// The middle of the font's "中", from the baseline: the line's visual middle.
    static func middle(_ font: NSFont) -> CGFloat {
        let key = "\(font.fontName) \(font.pointSize)"
        if let known = middles[key] { return known }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "中", attributes: [.font: font]))
        let box = CTLineGetImageBounds(line, nil)
        let middle = box.isEmpty ? font.capHeight / 2 : box.midY
        middles[key] = middle
        return middle
    }

    required init?(coder: NSCoder) { fatalError("Badge is not archived") }
}
