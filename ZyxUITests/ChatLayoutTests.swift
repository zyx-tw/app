import XCTest

/// The conversation's layout in the zyx app, from sample data: the room above the field after a new message, and
/// marks for pictures that read as words and leave a line as tall as one without them.
@MainActor
final class ChatLayoutTests: XCTestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testTheLastBubbleKeepsItsRoomAboveTheField() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15) || app.textFields.firstMatch.exists, "no field")
        let input = app.textViews.firstMatch.exists ? app.textViews.firstMatch : field
        input.tap()
        input.typeText("間距測試")
        app.buttons["送出"].tap()
        let sent = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "間距測試")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 5), "the message did not show")
        // At rest: a tap on the conversation puts the keyboard away; the view stays at its end.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.3)).tap()
        sleep(3)
        // The composer's card starts Space.small above its + button.
        let plus = app.buttons["附加檔案"].frame
        let last = app.staticTexts.allElementsBoundByIndex.filter { $0.frame.height > 0 && $0.frame.maxY < plus.minY }
            .max { $0.frame.maxY < $1.frame.maxY }
        XCTAssertNotNil(last, "no bubble above the field")
        let gap = plus.minY - last!.frame.maxY
        snap(app, "gap")
        // The words sit Space.medium inside their bubble, the bubble Space.section above the end, the card Space.small
        // above its button: 44 points from the words to the button.
        XCTAssertGreaterThanOrEqual(gap, 40, "the last words sit \(gap) points above the + button")
    }

    func testMarksReadAsWordsAndLeaveTheLineAsTall() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let badged = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "好，再幫我開一個新的")).firstMatch
        let plain = app.staticTexts["右下角那個按鈕太小了"].firstMatch
        XCTAssertTrue(badged.waitForExistence(timeout: 15), "no message with marks")
        XCTAssertTrue(badged.label.contains("圖片1 圖片2"), "the marks read \(badged.label)")
        XCTAssertTrue(plain.exists, "no plain one-line message")
        for _ in 0..<6 where !badged.isHittable { app.swipeDown() }
        sleep(1)
        snap(app, "marks")
        XCTAssertEqual(badged.frame.height, plain.frame.height, accuracy: 0.5, "a mark made its line taller")
    }

    /// Kilo's reaction shows as a badge on the person's message, and its block never shows as words.
    func testAReactionIsABadgeNotWords() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let badge = app.staticTexts["Kilo 回應 🫡"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 15), "no reaction badge")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "react")).firstMatch.exists,
                       "the reaction block shows as words")
    }

    /// The one-line composer holds its round buttons with the same room above, beside and below them: the send button
    /// on the right, the add button on the left (`ChatMetrics.composerInset`).
    func testTheComposersButtonsSitWithEqualInsets() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let bar = app.otherElements["composer"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 15), "no composer")
        // Send, or stop while Kilo works: the same button. Add is a menu.
        let any = app.descendants(matching: .any)
        let sendButton = any["送出"].firstMatch
        let send = sendButton.exists ? sendButton : any["停止"].firstMatch
        let add = any["附加檔案"].firstMatch
        XCTAssertTrue(send.exists && add.exists, "no send or add button: \(bar.debugDescription)")
        snap(app, "composer")
        let b = bar.frame, s = send.frame, a = add.frame
        let top = s.minY - b.minY, right = b.maxX - s.maxX, bottom = b.maxY - s.maxY
        XCTAssertEqual(top, right, accuracy: 1, "send: top \(top), right \(right) in \(b)")
        XCTAssertEqual(bottom, right, accuracy: 1, "send: bottom \(bottom), right \(right) in \(b)")
        let left = a.minX - b.minX
        XCTAssertEqual(a.minY - b.minY, left, accuracy: 1, "add: top \(a.minY - b.minY), left \(left)")
        XCTAssertEqual(b.maxY - a.maxY, left, accuracy: 1, "add: bottom \(b.maxY - a.maxY), left \(left)")
    }

    /// The round buttons are drawn at 38 points, but a finger 3 points outside the add button's edge still opens it:
    /// the touch area is the system's, at least 44 points.
    func testTheAddButtonTakesATapJustOutsideItsEdge() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let add = app.descendants(matching: .any)["附加檔案"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15), "no add button")
        let f = add.frame
        // 3 points above the drawn circle's top, on its middle line.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.minY - 3)).tap()
        XCTAssertTrue(app.buttons["照片"].waitForExistence(timeout: 3), "a tap 3 points outside the add button missed it")
    }
}
