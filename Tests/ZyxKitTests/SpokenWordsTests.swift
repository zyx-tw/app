import Testing
@testable import ZyxKit

struct SpokenWordsTests {
    @Test func anEmptyFieldTakesTheWordsAlone() {
        #expect(SpokenWords.join("", " 明天下午開會。") == "明天下午開會。")
    }

    @Test func silenceLeavesTheFieldAsItWas() {
        #expect(SpokenWords.join("先寫的 ", "  ") == "先寫的 ")
    }

    @Test func chineseRunsOnWithoutASpace() {
        #expect(SpokenWords.join("先寫的，", "再說的") == "先寫的，再說的")
        #expect(SpokenWords.join("用 Swift", "寫") == "用 Swift寫")
    }

    @Test func latinWordsKeepASpaceBetweenThem() {
        #expect(SpokenWords.join("pull", "request") == "pull request")
        #expect(SpokenWords.join("Done.", "Next") == "Done. Next")
        #expect(SpokenWords.join("pull ", "request") == "pull request")
    }

    @Test func noSpaceStaysBeforeAFullWidthMark() {
        #expect(SpokenWords.join("", "把它合併 ，然後部署 。") == "把它合併，然後部署。")
    }
}
