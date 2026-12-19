import XCTest

/// The Action button's intent brings Kilo to the front on the conversation with Kilo, its field ready.
///
/// Drives Spotlight in the simulator, so it runs on its own (`-only-testing:ZyxUITests/ShortcutTests`),
/// not in CI's conversation step. A launch by a shortcut takes no arguments: the host keeps the sample on
/// (`keepSampleOnWithoutArguments`), as `scripts/zyx-push-tap-test.sh` does.
@MainActor
final class ShortcutTests: ZyxUITestCase {
    private var app: XCUIApplication { XCUIApplication(bundleIdentifier: "tw.zyx.app") }

    /// Waits for the field to take the keyboard: the call reaches the app a moment after it is in front.
    private func focused(_ field: XCUIElement) -> Bool {
        let has = NSPredicate(format: "hasKeyboardFocus == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: has, object: field)], timeout: 5) == .completed
    }

    private func snap(_ name: String, _ of: XCUIApplication) {
        let shot = XCTAttachment(screenshot: of.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    /// The App Shortcut as Spotlight lists it, the same intent the Action button and Siri run.
    func testTheShortcutOpensKiloWithTheFieldReady() {
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        app.terminate()
        keepSampleOnWithoutArguments()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.press(.home)
        // The home screen's Search pill opens Spotlight, its field focused.
        let pill = springboard.otherElements["spotlight-pill"].firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 5), "no Spotlight")
        pill.tap()
        // Spotlight runs as an app of its own.
        let spotlight = XCUIApplication(bundleIdentifier: "com.apple.Spotlight")
        let field = spotlight.descendants(matching: .any).matching(NSPredicate(format: "elementType IN %@",
            [XCUIElement.ElementType.searchField.rawValue, XCUIElement.ElementType.textField.rawValue])).firstMatch
        if !field.waitForExistence(timeout: 5) {
            let tree = XCTAttachment(string: spotlight.debugDescription); tree.name = "spotlight"; tree.lifetime = .keepAlways; add(tree)
        }
        field.typeText("跟 Kilo 說")
        let shortcut = spotlight.staticTexts["跟 Kilo 說"].firstMatch
        XCTAssertTrue(shortcut.waitForExistence(timeout: 10), "no shortcut in Spotlight")
        snap("spotlight", spotlight)
        // Return opens the top hit, the shortcut.
        field.typeText("\n")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "Kilo did not open")
        let input = app.textViews["傳訊息"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertTrue(focused(input), "the field has no focus")
        snap("shortcut", app)
    }
}
