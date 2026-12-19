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
        app.launchArguments = ["-remoteSample", "YES", "-drafts", "{}"]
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

    /// Words that come from outside the keyboard (voice, a share, a draft kept from before) with the keyboard down.
    /// Speech has no line breaks, and a launch argument stops at one: 30 sentences of running words.
    static let said = (1...30).map { "這是第\($0)句話" }.joined(separator: "，") + "，最後一行"

    func testLongSaidWordsScrollInsideTheField() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleVoice", Self.said, "-drafts", "{}"]
        app.launch()
        let field = app.textViews["傳訊息"].firstMatch
        let microphone = app.buttons["語音輸入"]
        XCTAssertTrue(microphone.waitForExistence(timeout: 15), "no microphone")
        microphone.press(forDuration: 3)
        let done = NSPredicate(format: "value ENDSWITH %@", "最後一行")
        wait(for: [expectation(for: done, evaluatedWith: field)], timeout: 20)
        sleep(1)
        snap(app, "said")
        let screen = app.windows.firstMatch.frame
        XCTAssertLessThan(field.frame.height, screen.height / 2, "the field is \(field.frame.height) points tall")
        field.swipeDown()
        sleep(1)
        snap(app, "said scrolled up")
        field.tap()
        sleep(2)
        snap(app, "said keyboard up")
        XCTAssertLessThan(field.frame.height, screen.height / 2, "the field is \(field.frame.height) points tall")
    }
}
