import Foundation
import Testing
@testable import ZyxKit

@Suite struct FocusTests {
    let span = FocusSpan(app: "Xcode", bundle: "com.apple.dt.Xcode", title: "made-up — Focus.swift", start: 1_797_000_000, end: 1_797_000_600)

    @Test func aSpanFromTheMacIsTaken() {
        #expect(span.valid)
        #expect(FocusSpan.valid([span]))
    }

    @Test func aSpanThatEndsBeforeItStartsOrRunsPastADayIsRefused() {
        var backwards = span
        backwards.end = span.start - 1
        var long = span
        long.end = span.start + 86_401
        #expect(!backwards.valid)
        #expect(!long.valid)
    }

    @Test func aTitleIsCutAndCleanedBeforeItIsKept() {
        let title = FocusSpan.clean("  a\nb" + String(repeating: "x", count: 500))
        #expect(title?.count == FocusSpan.titleMost)
        #expect(title?.hasPrefix("ab") == true)
        #expect(FocusSpan.clean("   ") == nil)
        var raw = span
        raw.title = "line\nbreak"
        #expect(!raw.valid)
    }

    @Test func aReportHoldsOneToMostSpans() {
        #expect(!FocusSpan.valid([]))
        #expect(!FocusSpan.valid(Array(repeating: span, count: FocusSpan.most + 1)))
        #expect(FocusSpan.valid(Array(repeating: span, count: FocusSpan.most)))
    }
}
