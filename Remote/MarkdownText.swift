import SwiftUI
import UIKit

/// Claude's words, drawn the way they were written: lists, headings, code,
/// quotes and tables as blocks; bold, inline code and links inside each.
struct MarkdownText: View {
    let text: String
    /// As wide as its words, up to the width it is given: what a bubble wants. Otherwise it fills that width.
    var fits = false

    /// The room between 2 lines of one paragraph.
    static let lineSpacing: CGFloat = 8

    /// The room between 2 blocks (`ChatMetrics.blockGap`), for the body text at the reader's text size.
    static var blockGap: CGFloat {
        ChatMetrics.blockGap(size: UIFont.preferredFont(forTextStyle: .body).pointSize, lineSpacing: lineSpacing)
    }

    var body: some View {
        let blocks = Markdown.blocks(text)
        let gap = Self.blockGap
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                view(block)
                    .padding(.top, i == 0 ? 0 : Self.gap(blocks[i - 1], block, block: gap))
            }
        }
        .lineSpacing(Self.lineSpacing)
        .frame(maxWidth: fits ? nil : .infinity, alignment: .leading)
    }

    /// Items of one list sit `ChatMetrics.itemGap` apart; every other pair of blocks `block` apart.
    static func gap(_ before: Markdown.Block, _ after: Markdown.Block, block: CGFloat) -> CGFloat {
        if case .item = before, case .item = after { return ChatMetrics.itemGap }
        return block
    }

    @ViewBuilder private func view(_ block: Markdown.Block) -> some View {
        switch block {
        case .paragraph(let words):
            Text(Self.inline(words))
        case .heading(let level, let words):
            Text(Self.inline(words))
                .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .padding(.top, Space.tight)
        case .item(let marker, let depth, let words):
            HStack(alignment: .firstTextBaseline, spacing: Space.small) {
                Text(marker)
                    .monospacedDigit()
                    .fontWeight(marker == "•" ? .heavy : .regular)
                    .frame(minWidth: 14, alignment: .trailing)
                Text(Self.inline(words))
            }
            .padding(.leading, CGFloat(depth) * Space.edge)
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.footnote.monospaced())
                    .lineSpacing(3)
                    .padding(Space.medium)
            }
            .sideScroll()
            .background(.fill.quaternary, in: .rect(cornerRadius: Corner.inner))
        case .quote(let words):
            Text(Self.inline(words))
                .foregroundStyle(.secondary)
                .padding(.leading, Space.medium)
                .overlay(alignment: .leading) {
                    Capsule().fill(.fill.secondary).frame(width: 3)
                }
        case .rule:
            Divider()
        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, cells in
                        GridRow {
                            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                                Text(Self.inline(cell))
                                    .font(index == 0 ? .subheadline.bold() : .subheadline)
                            }
                        }
                        if index == 0 { Divider() }
                    }
                }
                .padding(Space.medium)
            }
            .sideScroll()
            .background(.fill.quaternary, in: .rect(cornerRadius: Corner.inner))
            .accessibilityIdentifier("table")
        }
    }

    /// Bold, code and links as written. Inline code is set in the code face
    /// and its own color, so a name reads as a name.
    static func inline(_ words: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var rich = try? AttributedString(markdown: words, options: options) else { return AttributedString(words) }
        for run in rich.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                rich[run.range].font = .callout.monospaced()
                rich[run.range].foregroundColor = Self.code
                rich[run.range].backgroundColor = Self.code.opacity(0.14)
            }
            if run.link != nil {
                rich[run.range].underlineStyle = .single
            }
        }
        return rich
    }

    private static let code = Color(red: 0.89, green: 0.45, blue: 0.36)
}

#Preview {
    ScrollView {
        MarkdownText(text: """
        新版已裝到 iPhone，PR **#42** 已開。

        - **上方**：捲動邊緣改成漸層模糊。
          - 巢狀的一點，含 `ci-wait` 指令。
        1. 讀 `AGENTS.md`
        2. 看 [PR](https://github.com/zyx-tw/app/pull/42)

        ## 標題

        ```
        swift test
        ```

        | 項目 | 結果 |
        |---|---|
        | alint | pass |
        """)
        .padding()
    }
}
