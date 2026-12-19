import AppKit
import Chat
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

/// The composer's text: plain words, where each attachment's mark (`[image 2]`) reads "圖片2" in the accent color.
/// The caret steps over a mark in one move, and one Backspace takes it out, with its attachment.
struct MarkField: NSViewRepresentable {
    @Binding var text: String
    /// The height the words need, up to `ComposerField.lines` lines; past that the field scrolls.
    @Binding var height: CGFloat
    /// What is attached: each one's mark becomes a badge that copies as the picture or the file.
    let attached: [Attachment]
    let font: NSFont
    let editable: Bool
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
            // The caret's line in sight once the field has its new height (#353).
            DispatchQueue.main.async { view.scrollRangeToVisible(view.selectedRange()) }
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
            var marked = attributes
            marked[.foregroundColor] = NSColor.controlAccentColor
            marked[Mark.key] = Mark(tag: item.tag, kind: item.kind)
            out.append(NSAttributedString(string: PictureMarks.shown(String(item.tag.dropFirst().dropLast())), attributes: marked))
            rest = rest[range.upperBound...]
        }
        return out
    }

    /// The words as the draft holds them: each mark's words back as its tag.
    static func plain(_ storage: NSAttributedString?) -> String {
        guard let storage else { return "" }
        var out = ""
        storage.enumerateAttribute(Mark.key, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let mark = value as? Mark { out += mark.tag }
            else { out += (storage.string as NSString).substring(with: range) }
        }
        return out
    }

    /// The whole of each mark that `range` touches: a mark is one unit for the caret, a selection and delete.
    static func whole(_ range: NSRange, in storage: NSAttributedString) -> NSRange {
        var start = range.location, end = NSMaxRange(range)
        func mark(at index: Int) -> NSRange? {
            guard index >= 0, index < storage.length else { return nil }
            var found = NSRange()
            return storage.attribute(Mark.key, at: index, effectiveRange: &found) == nil ? nil : found
        }
        if let first = mark(at: start), first.location < start { start = first.location }
        if let last = mark(at: end - 1 >= start ? end - 1 : end), NSMaxRange(last) > end, last.location < end { end = NSMaxRange(last) }
        if range.length == 0, let inside = mark(at: range.location), inside.location < range.location { return inside }
        return NSRange(location: start, length: end - start)
    }

    /// The height the words in `view` take, marked words still being composed too, from 1 line up to
    /// `ComposerField.lines`.
    @MainActor static func height(of view: NSTextView, font: NSFont) -> CGFloat? {
        guard let manager = view.layoutManager, let container = view.textContainer else { return nil }
        manager.ensureLayout(for: container)
        return ComposerField.height(words: manager.usedRect(for: container).height, line: manager.defaultLineHeight(for: font))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkField
        weak var view: NSTextView?

        init(_ parent: MarkField) { self.parent = parent }

        /// The caret never stops inside a mark: it goes to the mark's far side in the way it was moving.
        func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
                      toCharacterRange new: NSRange) -> NSRange {
            guard !textView.hasMarkedText(), let storage = textView.textStorage else { return new }
            let whole = MarkField.whole(new, in: storage)
            guard whole != new else { return new }
            if new.length == 0 {
                return NSRange(location: new.location >= old.location ? NSMaxRange(whole) : whole.location, length: 0)
            }
            return whole
        }

        /// A change that touches part of a mark takes the whole mark: one Backspace deletes it.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard !textView.hasMarkedText(), let storage = textView.textStorage else { return true }
            let whole = MarkField.whole(range, in: storage)
            guard whole != range else { return true }
            let words = replacementString ?? ""
            if textView.shouldChangeText(in: whole, replacementString: words) {
                storage.replaceCharacters(in: whole, with: NSAttributedString(string: words, attributes: textView.typingAttributes))
                textView.setSelectedRange(NSRange(location: whole.location + (words as NSString).length, length: 0))
                textView.didChangeText()
            }
            return false
        }

        /// What is typed next is plain words, never part of the mark beside the caret.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view else { return }
            view.typingAttributes = [.font: parent.font, .foregroundColor: NSColor.labelColor]
        }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            let words = MarkField.plain(view.textStorage)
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
            guard let view, let height = MarkField.height(of: view, font: parent.font) else { return }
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
        storage.enumerateAttribute(Mark.key, in: range) { value, part, _ in
            guard let badge = value as? Mark else {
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
            objects.insert(MarkField.plain(sub) as NSString, at: 0)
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

/// An attachment's mark in the words: `[image 2]` reads "圖片2" in the accent color, in the words' own font and
/// line. The attribute on those words says which attachment they stand for; the field keeps them one unit.
final class Mark: NSObject {
    static let key = NSAttributedString.Key("tw.zyx.mark")
    let tag: String
    let kind: Attachment.Kind

    init(tag: String, kind: Attachment.Kind) {
        self.tag = tag
        self.kind = kind
    }
}
