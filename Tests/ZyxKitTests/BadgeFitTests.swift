import Testing
@testable import ZyxKit

@Test func aBadgeCentresOnTheLinesMiddle() {
    // Maple Mono NF CN at 15 points: "中" spans -1.2 to 12.6, a badge is the capitals and 2 points, 13.
    #expect(BadgeFit.offset(height: 13, middle: 5.7) == -1)
    // Its middle then sits within half a point of the glyphs' middle.
    let offset = BadgeFit.offset(height: 13, middle: 5.7)
    #expect(abs(offset + 13 / 2 - 5.7) <= 0.5)
    // A badge no taller than twice the middle sits on the baseline.
    #expect(BadgeFit.offset(height: 11, middle: 5.5) == 0)
}
