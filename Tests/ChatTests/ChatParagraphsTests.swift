import Testing
import SwiftUI
@testable import Chat

// Issue #363: the person's words split at blank lines, with no empty paragraph at either end.
@Test func splitsThePersonsWordsAtBlankLines() {
    #expect(ChatParagraphs<EmptyView>.split("一\n\n二\n三") == ["一", "二\n三"])
    #expect(ChatParagraphs<EmptyView>.split("\n\n一\n \n\n\n二\n\n") == ["一", "二"])
    #expect(ChatParagraphs<EmptyView>.split("只有一行") == ["只有一行"])
    #expect(ChatParagraphs<EmptyView>.split("") == [""])
}

// The room between blocks is the line spacing and 0.7 of a line (1.25 times the size) more: more than between 2 lines.
@MainActor @Test func aBlockGapIsWiderThanALine() {
    #expect(ChatMetrics.blockGap(size: 17, lineSpacing: 8) == 23)
    #expect(ChatMetrics.blockGap(size: 13, lineSpacing: 3.9) == 3.9 + 11)
    #expect(ChatMetrics.blockGap(size: 13, lineSpacing: 3.9) > ChatMetrics.itemGap)
}
