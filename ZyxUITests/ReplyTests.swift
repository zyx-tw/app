import XCTest

/// A reply to one message, as in the portal's chat: picked from the long press or a swipe to the right, its quote
/// waits above the field and can be cancelled, and once sent it sits above the person's bubble, where a tap goes back
/// to the message it answers.
@MainActor
final class ReplyTests: XCTestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    /// On screen, not only in the list's hierarchy: a lazy list keeps rows scrolled away, and `isHittable` may
    /// still say yes for them.
    private func onScreen(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let screen = app.windows.firstMatch.frame
        return element.frame.minY >= screen.minY + 100 && element.frame.maxY <= screen.maxY - 100
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-drafts", "{}"]
        app.launch()
        return app
    }

    /// The long press offers Reply; its bar shows above the field, and its cross takes it away again.
    func testAReplyFromTheMenuCanBeCancelled() {
        continueAfterFailure = false
        let app = launch()
        let kilo = app.staticTexts["我改成 40 點，跟其他按鈕一樣。"].firstMatch
        XCTAssertTrue(kilo.waitForExistence(timeout: 15), "no message of Kilo's")
        for _ in 0..<6 where !kilo.isHittable { app.swipeDown() }
        kilo.press(forDuration: 1)
        let reply = app.buttons["回覆"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "the long press offers no 回覆")
        reply.tap()
        XCTAssertTrue(app.staticTexts["回覆 Kilo"].waitForExistence(timeout: 5), "no reply bar above the field")
        snap(app, "1-replying")
        app.buttons["取消回覆"].tap()
        XCTAssertTrue(app.staticTexts["回覆 Kilo"].waitForNonExistence(timeout: 5), "the reply bar stays after cancel")
    }

    /// A reply to an old message, read by scrolling back: sent, its quote is above the bubble, and a tap on the quote
    /// brings the old message back on screen.
    func testASentReplyGoesBackToItsMessage() {
        continueAfterFailure = false
        let app = launch()
        XCTAssertTrue(app.staticTexts["右下角那個按鈕太小了"].waitForExistence(timeout: 15))
        // Back to the older page, read as the top is reached. Hittable is not enough: a swipe can leave the message
        // under the status bar, which still counts as hittable but takes the drag below for itself.
        let old = app.staticTexts["較早的訊息 2"].firstMatch
        for _ in 0..<12 where !onScreen(old, in: app) { app.swipeDown() }
        XCTAssertTrue(old.waitForExistence(timeout: 10), "the older page did not load")
        XCTAssertTrue(onScreen(old, in: app), "the old message stays at the edge of the screen")
        snap(app, "2-before-swipe")
        // A swipe to the right on it starts the reply.
        let start = old.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 160, dy: 0)))
        XCTAssertTrue(app.staticTexts["回覆 Kilo"].waitForExistence(timeout: 5), "a swipe to the right does not reply")
        snap(app, "2-swiped")
        let field = app.textViews.firstMatch
        field.tap()
        field.typeText("這則還算數嗎")
        app.buttons["送出"].tap()
        let sent = app.staticTexts["這則還算數嗎"].firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 5), "the reply did not show")
        XCTAssertFalse(app.staticTexts["回覆 Kilo"].exists, "the reply bar stays after the send")
        // Held by the conversation, the quote still shows above the words.
        sleep(3)
        let quote = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "較早的訊息 2")).firstMatch
        XCTAssertTrue(quote.waitForExistence(timeout: 5), "no quote above the sent bubble")
        XCTAssertLessThan(quote.frame.maxY, sent.frame.minY + 1, "the quote is not above the words")
        snap(app, "3-sent")
        // The quote's own line reads the same words too: the message is the one outside it. Once gone back, the
        // quote may have left the lazy list.
        func message() -> Bool {
            app.staticTexts.matching(NSPredicate(format: "label == %@", "較早的訊息 2")).allElementsBoundByIndex
                .contains { onScreen($0, in: app) && !(quote.exists && quote.frame.contains($0.frame)) }
        }
        XCTAssertFalse(message(), "the old message is still on screen; nothing to go back to")
        quote.tap()
        sleep(2)
        snap(app, "4-went-back")
        XCTAssertTrue(message(), "a tap on the quote did not bring its message back")
    }
}
