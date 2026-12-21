import XCTest

/// Claude Code compacts the home conversation and kilod's latest page loses most of its head at once (issue #428).
/// The chat must never go black: the rows on screen stay, and the newest arrives under them.
@MainActor
final class CompactTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func launch(compactAfter seconds: Int) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleCompact", "\(seconds)"]
        app.launch()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '對話 80'")).firstMatch
            .waitForExistence(timeout: 20), "the long conversation did not show")
        return app
    }

    /// The conversation's words that are on screen now.
    private func onScreen(_ app: XCUIApplication) -> Int {
        let screen = app.windows.firstMatch.frame
        let words = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '對話' OR label == '壓縮後的回覆'"))
        return words.allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty && screen.intersects($0.frame) }.count
    }

    func testTheEndStaysInSightThroughACompaction() {
        let app = launch(compactAfter: 12)
        sleep(2)
        snap(app, "1-before")
        sleep(14)
        snap(app, "2-after")
        XCTAssertTrue(app.staticTexts["壓縮後的回覆"].waitForExistence(timeout: 5), "the newest did not arrive")
        XCTAssertGreaterThan(onScreen(app), 0, "the chat went blank after the compaction")
    }

    func testRowsScrolledBackToStayThroughACompaction() {
        let app = launch(compactAfter: 14)
        sleep(2)
        // The person scrolls back a little: no longer at the end.
        app.swipeDown(velocity: .slow)
        sleep(2)
        snap(app, "1-scrolled-back")
        XCTAssertGreaterThan(onScreen(app), 0, "nothing on screen before the compaction")
        sleep(14)
        snap(app, "2-after")
        XCTAssertGreaterThan(onScreen(app), 0, "the chat went blank after the compaction")
    }

    func testRowsFarBackStayThroughACompaction() {
        let app = launch(compactAfter: 25)
        sleep(2)
        // The person scrolls far back, to rows the compacted page no longer holds.
        for _ in 0..<8 { app.swipeDown(velocity: .fast); usleep(300_000) }
        sleep(2)
        snap(app, "1-far-back")
        XCTAssertGreaterThan(onScreen(app), 0, "nothing on screen before the compaction")
        sleep(25)
        snap(app, "2-after")
        XCTAssertGreaterThan(onScreen(app), 0, "the chat went blank after the compaction")
    }

    func testTheChatShowsAfterACompactionWhileInTheBackground() {
        let app = launch(compactAfter: 14)
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(16)
        app.activate()
        sleep(4)
        snap(app, "after-coming-back")
        XCTAssertGreaterThan(onScreen(app), 0, "the chat went blank after coming back")
    }
}
