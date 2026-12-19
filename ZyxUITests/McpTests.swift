import XCTest

/// `/mcp` typed in the conversation opens the MCP page: the servers waiting for a sign-in come first, and one signs
/// in through its page and the way back to the phone (`-remoteSampleLogin`, dev.zyx.tw/kilo/callback-sample.html).
@MainActor
final class McpTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func open(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"] + arguments
        app.launch()
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        // The first read of the conversation says the host answers /mcp: before it, /mcp goes as words. The first
        // launch on a fresh simulator is slow, so wait for the conversation itself (its page card), not a set time.
        let card = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "dev.zyx.tw/dev-switch-1207")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the conversation was never read")
        sleep(1)
        field.tap()
        clear(field)
        field.typeText("/mcp")
        app.buttons["送出"].tap()
        XCTAssertTrue(app.navigationBars["MCP"].waitForExistence(timeout: 10), "typing /mcp opened no page")
        return app
    }

    func testTypedMcpOpensOnTheServersToSignIn() {
        continueAfterFailure = true
        let app = open([])
        XCTAssertTrue(app.staticTexts["需要登入"].waitForExistence(timeout: 10))
        for name in ["Carrel", "TTS", "Viewer"] {
            XCTAssertTrue(app.buttons["登入 \(name)"].isHittable, "\(name) is not on the first screen")
        }
        XCTAssertFalse(app.switches.firstMatch.exists, "a switch shows, which kilo cannot apply")
        snap(app, "mcp-page")
    }

    func testASignInComesBackAndTheServerConnects() throws {
        try XCTSkipUnless(Self.devReachable, "the sample's sign-in page is on dev.zyx.tw, which does not answer here")
        continueAfterFailure = true
        // The sample signs in to Carrel by itself once the page opens.
        let app = open(["-remoteSampleLogin", "51603"])
        // The system asks once whether the app may open the sign-in page.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let go = springboard.buttons["Continue"].exists ? springboard.buttons["Continue"] : springboard.buttons["繼續"]
        if go.waitForExistence(timeout: 8) { go.tap() }
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["登入 Carrel"])
        waitForExpectations(timeout: 40)
        snap(app, "signed-in")
        // Now among the connected plugins, further down the page.
        let connected = app.staticTexts["已連線，97 個工具"]
        for _ in 0..<6 where !connected.exists { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(connected.exists, "Carrel does not show as connected")
        snap(app, "connected")
    }
}
