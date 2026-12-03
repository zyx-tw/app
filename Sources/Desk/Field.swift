import AppKit
import SwiftUI

/// The keys the composer answers itself. Each says whether it took the key; a key not taken does what the text view
/// does with it (Shift+Return starts a new line, Up moves the caret).
struct FieldKeys {
    var send: () -> Bool
    var tab: () -> Bool
    var up: () -> Bool
    var down: () -> Bool
    var escape: () -> Bool
}

/// The composer's text: plain words, where each attachment's mark (`[image 2]`) shows as one badge. The caret steps
/// over a badge in one move, and one Backspace takes it out, with its attachment.
struct BadgeField: NSViewRepresentable {
    @Binding var text: String
    /// The height the words need, up to `lines` lines; past that the field scrolls.
    @Binding var height: CGFloat
    let tags: [String]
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
            let found = tags.compactMap { tag in rest.range(of: tag).map { (tag, $0) } }.min { $0.1.lowerBound < $1.1.lowerBound }
            guard let (tag, range) = found else { out.append(NSAttributedString(string: String(rest), attributes: attributes)); break }
            out.append(NSAttributedString(string: String(rest[..<range.lowerBound]), attributes: attributes))
            let badge = NSMutableAttributedString(attachment: Badge(tag: tag, font: font))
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
final class PlainTextView: NSTextView {
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}

/// An attachment's mark drawn as a badge in the words: `[image 2]` reads "image 2" on a tinted capsule.
final class Badge: NSTextAttachment {
    let tag: String

    init(tag: String, font: NSFont) {
        self.tag = tag
        super.init(data: nil, ofType: nil)
        let label = String(tag.dropFirst().dropLast())
        let small = NSFont.systemFont(ofSize: font.pointSize * 0.85, weight: .medium)
        let words = NSAttributedString(string: label, attributes: [.font: small, .foregroundColor: NSColor.labelColor])
        let size = NSSize(width: ceil(words.size().width) + 14, height: ceil(font.ascender - font.descender))
        image = NSImage(size: size, flipped: false) { rect in
            NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let text = words.size()
            words.draw(at: NSPoint(x: (rect.width - text.width) / 2, y: (rect.height - text.height) / 2))
            return true
        }
        bounds = CGRect(x: 0, y: font.descender, width: size.width, height: size.height)
    }

    required init?(coder: NSCoder) { fatalError("Badge is not archived") }
}
