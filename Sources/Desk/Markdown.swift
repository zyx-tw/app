import SwiftUI

/// Claude's reply as blocks: headings, lists, quotes, code and tables, with inline styles inside each.
struct Markdown: View {
    let text: String

    enum Block {
        case heading(level: Int, text: String)
        case paragraph(String)
        case item(marker: String, depth: Int, text: String)
        case quote(String)
        case code(String)
        case table([String])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { draw($0.element) }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func draw(_ block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Self.inline(text).font(Mono.font(level == 1 ? 18 : level == 2 ? 16 : Mono.size, weight: .bold)).padding(.top, 4)
        case .paragraph(let text):
            Self.inline(text)
        case .item(let marker, let depth, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Self.inline(text)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let text):
            Self.inline(text).foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).padding(10)
            }
            .background(.fill.quaternary, in: .rect(cornerRadius: 8))
        case .table(let rows):
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    if i > 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    GridRow {
                        ForEach(Array(Self.cells(row).enumerated()), id: \.offset) {
                            Self.inline($0.element)
                                .font(Mono.font(Mono.size, weight: i == 0 ? .bold : .regular))
                                .foregroundStyle(i == 0 ? .secondary : .primary)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(.vertical, 4)
        }
    }

    static func inline(_ text: String) -> Text {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text))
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
