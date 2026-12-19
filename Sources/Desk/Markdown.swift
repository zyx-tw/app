import AppKit
import Chat
import SwiftUI
import Chat

/// Claude's reply as blocks: headings, lists, quotes, code and tables, with inline styles inside each.
@available(macOS 26, *)
struct Markdown: View {
    let text: String
    /// Fade the newest characters in, for a reply still being written.
    var trail = false
    @Environment(\.textSize) private var size

    enum Block {
        case heading(level: Int, text: String)
        case paragraph(String)
        case item(marker: String, depth: Int, text: String)
        case quote(String)
        case code(String)
        case table([String])
    }

    var body: some View {
        let blocks = Self.blocks(text)
        let gap = ChatMetrics.blockGap(size: size, lineSpacing: Self.lineSpacing(size))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                Group {
                    // The paragraph being written is SwiftUI text until it is done: an AppKit text view laid itself
                    // out again for every piece (#207). Done, it becomes the selectable `Inline` like the rest.
                    if trail, i == blocks.count - 1, case .paragraph(let words) = block {
                        LiveInline(text: words)
                    } else {
                        draw(block).environment(\.trail, trail && i == blocks.count - 1)
                    }
                }
                .padding(.top, i == 0 ? 0 : Self.gap(blocks[i - 1], block, block: gap))
            }
        }
        .textSelection(.enabled)
    }

    /// The room between 2 lines of one paragraph, for words of `size` points: the conversation's own.
    static func lineSpacing(_ size: CGFloat) -> CGFloat { size * 0.3 }

    /// Items of one list, and lines of one quote, sit `ChatMetrics.itemGap` apart; every other pair `block` apart.
    static func gap(_ before: Block, _ after: Block, block: CGFloat) -> CGFloat {
        switch (before, after) {
        case (.item, .item), (.quote, .quote): ChatMetrics.itemGap
        default: block
        }
    }

    @ViewBuilder private func draw(_ block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Inline(text: text, size: level == 1 ? size + 5 : level == 2 ? size + 3 : size, bold: true).padding(.top, 4)
        case .paragraph(let text):
            Inline(text: text)
        case .item(let marker, let depth, let text):
            HStack(alignment: .top, spacing: 6) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Inline(text: text)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let text):
            Inline(text: text, secondary: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
        case .code(let text):
            CodeBlock(text: text)
        case .table(let rows):
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    if i > 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    GridRow {
                        ForEach(Array(Self.cells(row).enumerated()), id: \.offset) {
                            Inline(text: $0.element, bold: i == 0, secondary: i == 0)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// Inline code in Claude Code's own lavender, on a faint tint; links in the accent color.
    static let code = Color(red: 0.69, green: 0.73, blue: 0.98)

    /// The text with its inline styles, for AppKit: bold, inline code on a tint, and links that the text view
    /// draws in the accent color with a pointing hand over them.
    static func rich(_ text: String, size: CGFloat, bold: Bool, color: NSColor) -> NSMutableAttributedString {
        let parsed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing(size)
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            let strong = bold || intent.contains(.stronglyEmphasized)
            var attributes: [NSAttributedString.Key: Any] = [
                .font: Mono.nsFont(size, weight: strong ? .bold : .regular),
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]
            if intent.contains(.code) {
                attributes[.foregroundColor] = NSColor(code)
                attributes[.backgroundColor] = NSColor(code).withAlphaComponent(0.12)
                // A click copies it whole, as a command is meant to be pasted.
                attributes[.copyOnClick] = String(parsed[run.range].characters)
                attributes[.cursor] = NSCursor.pointingHand
            }
            if let url = run.link { attributes[.link] = url }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return result
    }

    /// Light syntax colors for any language: comments, strings, numbers and common keywords.
    static func highlight(_ text: String) -> AttributedString {
        var string = AttributedString(text)
        let rules: [(String, Color)] = [
            (#"\b(def|class|return|if|elif|else|for|while|in|import|from|as|with|try|except|finally|raise|pass|break|continue|and|or|not|is|None|True|False|lambda|yield|async|await|func|let|var|const|function|struct|enum|fn|pub|use|mod|impl|match|case|switch|default|guard|package|type|interface|export|new|this|self|nil|null|true|false)\b"#, Color(red: 0.98, green: 0.55, blue: 0.75)),
            (#"\b\d+(\.\d+)?\b"#, Color(red: 0.98, green: 0.72, blue: 0.45)),
            (#"(\"[^\"\n]*\"|'[^'\n]*')"#, Color(red: 0.62, green: 0.86, blue: 0.55)),
            (#"(#|//)[^\n]*"#, Color.secondary),
        ]
        // Later rules win: a keyword inside a string or a comment takes the string's or the comment's color.
        for (pattern, color) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text),
                      let lower = AttributedString.Index(range.lowerBound, within: string),
                      let upper = AttributedString.Index(range.upperBound, within: string) else { continue }
                string[lower..<upper].foregroundColor = color
            }
        }
        return string
    }

    static func cells(_ row: String) -> [String] {
        row.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Splits the text into blocks, line by line. Lines of one paragraph stay together.
    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var table: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !table.isEmpty { blocks.append(.table(table)); table = [] }
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))); code = nil }
                else { flush(); code = [] }
                continue
            }
            if code != nil { code?.append(line); continue }
            if trimmed.isEmpty { flush(); continue }
            if trimmed.hasPrefix("|") {
                if !paragraph.isEmpty { flush() }
                // The row of dashes under the header carries no text.
                if trimmed.allSatisfy({ "|-: ".contains($0) }) { continue }
                table.append(trimmed)
                continue
            }
            if !table.isEmpty { flush() }
            let depth = (line.prefix { $0 == " " }.count) / 2
            if let hashes = trimmed.firstIndex(where: { $0 != "#" }), trimmed.hasPrefix("#"),
               trimmed[hashes] == " " {
                flush()
                blocks.append(.heading(level: trimmed.distance(from: trimmed.startIndex, to: hashes),
                                       text: String(trimmed[hashes...]).trimmingCharacters(in: .whitespaces)))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flush()
                blocks.append(.item(marker: "•", depth: depth, text: String(trimmed.dropFirst(2))))
            } else if let dot = trimmed.firstIndex(of: "."), trimmed[..<dot].allSatisfy(\.isNumber), !trimmed[..<dot].isEmpty,
                      trimmed[trimmed.index(after: dot)...].hasPrefix(" ") {
                flush()
                blocks.append(.item(marker: String(trimmed[...dot]), depth: depth,
                                    text: String(trimmed[trimmed.index(dot, offsetBy: 2)...])))
            } else if trimmed.hasPrefix(">") {
                flush()
                blocks.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else {
                paragraph.append(line)
            }
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }
}

extension EnvironmentValues {
    /// The block is the newest part of a reply still being written: its last characters fade in.
    @Entry var trail = false
}

extension NSAttributedString.Key {
    /// Inline code: the words a click copies.
    static let copyOnClick = NSAttributedString.Key("kiloCopyOnClick")
}

/// Copies the words to the clipboard.
@MainActor func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// A code block: a click copies it, and it flashes to say so. Its words are not selectable, so a click is enough.
@available(macOS 26, *)
struct CodeBlock: View {
    let text: String
    @State private var copied = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(Markdown.highlight(text)).padding(10)
        }
        .background(copied ? AnyShapeStyle(Color.green.opacity(0.18)) : AnyShapeStyle(.fill.quaternary),
                    in: .rect(cornerRadius: 8))
        .contentShape(.rect(cornerRadius: 8))
        .onTapGesture {
            copyToPasteboard(text)
            copied = true
            Task { try? await Task.sleep(for: .seconds(0.6)); copied = false }
        }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.15), value: copied)
        .help("Click to copy")
    }
}

/// A text view whose inline code copies itself on a plain click; a drag still selects, as anywhere else.
final class CopyTextView: NSTextView {
    /// Answers the message the text is in: Reply leads the right click's menu, as the bubble's own menu has it.
    var reply: (() -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard reply != nil else { return menu }
        let item = NSMenuItem(title: QuoteWords.mac.action, action: #selector(replyPicked), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "arrowshape.turn.up.left", accessibilityDescription: nil)
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func replyPicked() { reply?() }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
        guard event.clickCount == 1, selectedRange().length == 0, let manager = layoutManager,
              let container = textContainer, let storage = textStorage, storage.length > 0 else { return }
        var fraction: CGFloat = 0
        let glyph = manager.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: &fraction)
        // A click past the end of a line lands on its last glyph: only a click on the glyph itself counts.
        guard manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(point)
        else { return }
        let index = manager.characterIndexForGlyph(at: glyph)
        var range = NSRange()
        guard index < storage.length,
              let words = storage.attribute(.copyOnClick, at: index, effectiveRange: &range) as? String else { return }
        copyToPasteboard(words)
        manager.addTemporaryAttribute(.backgroundColor, value: NSColor.systemGreen.withAlphaComponent(0.3),
                                      forCharacterRange: range)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak manager] in
            manager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        }
    }
}

/// A run of inline text in an AppKit text view: selectable, with links that open on a click under a pointing hand,
/// as in any Mac app. While a reply is written its last characters fade in.
@available(macOS 26, *)
struct Inline: NSViewRepresentable {
    let text: String
    var size: CGFloat?
    var bold = false
    var secondary = false
    func makeNSView(context: Context) -> NSTextView {
        let view = CopyTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor,
                                   .underlineStyle: NSUnderlineStyle.single.rawValue,
                                   .cursor: NSCursor.pointingHand]
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        (view as? CopyTextView)?.reply = context.environment.replyAction
        apply(to: view, environment: context.environment, cache: context.coordinator)
    }

    func makeCoordinator() -> Cache { Cache() }

    /// What one row worked out last: its styled text, and its height at each width SwiftUI asked about. Layout asks
    /// several times a frame, and a reply being written changes the words many times a second, so without it every
    /// ask parsed the Markdown and laid the text out from nothing.
    @MainActor final class Cache {
        var key: Key?
        var rich = NSAttributedString()
        var sizes: [CGFloat: CGSize] = [:]

        struct Key: Equatable {
            let text: String, size: CGFloat, bold: Bool, secondary: Bool
        }

        func rich(for key: Key) -> NSAttributedString {
            if key != self.key {
                self.key = key
                rich = Markdown.rich(key.text, size: key.size, bold: key.bold,
                                     color: key.secondary ? .secondaryLabelColor : .labelColor)
                sizes = [:]
            }
            return rich
        }
    }

    /// Puts the text in the view. Sizing calls it too: SwiftUI may measure before it updates the view.
    private func apply(to view: NSTextView, environment: EnvironmentValues, cache: Cache) {
        let base = cache.rich(for: .init(text: text, size: size ?? environment.textSize, bold: bold, secondary: secondary))
        let string = NSMutableAttributedString(attributedString: base)
        if environment.trail { Self.fade(string) }
        if view.textStorage?.isEqual(to: string) != true {
            Perf.setText += 1
            view.textStorage?.setAttributedString(string)
        }
    }

    /// The trail: the 14 characters before the end take a graded alpha, as `Inline` drew them before #207.
    static func fade(_ string: NSMutableAttributedString) {
        let length = string.length
        let span = min(14, length)
        for k in 0..<span {
            let at = length - span + k
            let alpha = CGFloat(span - k) / 15
            guard let color = string.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor else { continue }
            string.addAttribute(.foregroundColor, value: color.withAlphaComponent(color.alphaComponent * (1 - alpha)),
                                range: NSRange(location: at, length: 1))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        // Measured apart from the view, whose own container follows the frame SwiftUI gives it.
        let cache = context.coordinator
        let string = cache.rich(for: .init(text: text, size: size ?? context.environment.textSize, bold: bold,
                                           secondary: secondary))
        let width = proposal.width.map { $0.isFinite ? $0 : 100_000 } ?? 100_000
        Perf.sized += 1
        if let known = cache.sizes[width] { return known }
        Perf.laidOut += 1
        let storage = NSTextStorage(attributedString: string)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let fits = CGSize(width: ceil(min(used.width, width)), height: ceil(used.height))
        cache.sizes[width] = fits
        return fits
    }
}

/// The paragraph of a reply still being written, as SwiftUI text: the same styled words and the same trail as
/// `Inline`, without an AppKit text view to lay out again for every piece.
@available(macOS 26, *)
struct LiveInline: View {
    let text: String
    @Environment(\.textSize) private var size

    var body: some View {
        let string = Markdown.rich(text, size: size, bold: false, color: .labelColor)
        Inline.fade(string)
        Perf.liveDrawn += 1
        let styled = (try? AttributedString(string, including: \.appKit)) ?? AttributedString(text)
        return Text(styled).fixedSize(horizontal: false, vertical: true)
    }
}
