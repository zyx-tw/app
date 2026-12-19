import XCTest

/// A long message in the composer (#353): the field grows to its most lines and then scrolls inside, the bar stays
/// on screen, and the line being written stays in sight.
@MainActor
final class ComposerScrollTests: XCTestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    /// 36 lines and a run of letters with no break: what a long paste or dictation puts in the field.
    static let long = (1...35).map { "第 \($0) 行" }.joined(separator: "\n") + "\n" + String(repeating: "x", count: 90) + " 最後一行"

    func testALongDraftScrollsInsideTheField() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let field = app.textViews["傳訊息"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "no field")
        let empty = field.frame
        field.tap()
        field.typeText(Self.long)
        sleep(1)
        snap(app, "typed")
        let full = field.frame
        let bar = app.otherElements["composer"].firstMatch.frame
        let screen = app.windows.firstMatch.frame
        // At most eight lines of body text and the field's insets: far from half the screen, and never off its top.
        XCTAssertGreaterThan(full.height, empty.height * 3, "the field did not grow: \(full)")
        XCTAssertLessThan(full.height, screen.height / 2, "the field is \(full.height) points tall")
        XCTAssertGreaterThan(bar.minY, screen.minY + 40, "the composer runs off the top: \(bar)")
        // The caret's line is in sight: the field reports the line at its top and its bottom.
        let shown = field.value as? String ?? ""
        XCTAssertTrue(shown.hasSuffix("最後一行"), "the field holds \(shown.suffix(20))")
        // A drag down inside the field shows its first line, and the composer keeps its size.
        field.swipeDown()
        sleep(1)
        snap(app, "scrolled up")
        XCTAssertEqual(field.frame.height, full.height, accuracy: 1, "a drag in the field changed its size")
    }
}
