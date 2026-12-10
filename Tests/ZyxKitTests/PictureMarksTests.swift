import Testing
@testable import ZyxKit

@Test func theComposersMarksAreBadgesAndClaudeCodesGoWhenBothAreThere() {
    #expect(PictureMarks.pieces("[Image #6][image 1] 這個分頁說") == [.mark("image 1"), .words(" 這個分頁說")])
    #expect(PictureMarks.pieces("看 [image 1] 和 [image 3]") == [.words("看 "), .mark("image 1"), .words(" 和 "), .mark("image 3")])
}

@Test func claudeCodesMarksAloneAreNumberedInOrder() {
    #expect(PictureMarks.pieces("[Image #6] [Image #7] 兩張") == [.mark("image 1"), .words(" "), .mark("image 2"), .words(" 兩張")])
}

@Test func wordsWithNoMarkStayAsTheyAre() {
    #expect(PictureMarks.pieces("[image] and [Image #x]") == [.words("[image] and [Image #x]")])
    #expect(!PictureMarks.has("plain words"))
    #expect(PictureMarks.has("[image 2]"))
}

@Test func aBadgeHasAGapOnEachSide() {
    #expect(PictureMarks.pieces("[image 1] [image 2]現在很擠") == [.mark("image 1"), .words(" "), .mark("image 2"), .words(" 現在很擠")])
    #expect(PictureMarks.pieces("看[image 1][image 2]") == [.words("看 "), .mark("image 1"), .words(" "), .mark("image 2")])
}

@Test func aMarkReadsAsWords() {
    #expect(PictureMarks.shown("image 2") == "圖片2")
    #expect(PictureMarks.shown("file 1") == "檔案1")
    #expect(PictureMarks.shown("other") == "other")
}
