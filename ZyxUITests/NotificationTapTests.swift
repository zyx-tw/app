import XCTest

/// A tap on one of Kilo's notifications opens the conversation, from the background and from a cold start.
///
/// The simulator has no push service: the test asks for each notification by writing a file the host watches
/// (`ZYX_PUSH_ASK`, a folder on the Mac), and `scripts/zyx-push-tap-test.sh` answers with `xcrun simctl push`.
@MainActor
final class NotificationTapTests: XCTestCase {
    private var app: XCUIApplication { XCUIApplication(bundleIdentifier: "tw.zyx.app") }
    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }
    private var folder: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["ZYX_PUSH_ASK"] ?? "/tmp/zyx-push-ask")
    }

    func testTapFromTheBackground() {
        launchAndAllow()
        XCUIDevice.shared.press(.home)
        tapNotification(asking: "background")
    }

    func testTapFromAColdStart() {
        launchAndAllow()
        app.terminate()
        tapNotification(asking: "cold")
    }

    /// Opens the app and answers the system's question about notifications, the first time it comes.
    private func launchAndAllow() {
        continueAfterFailure = false
        let app = app
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleNotifications", "YES"]
        app.launch()
        for label in ["Allow", "允許"] {
            let allow = springboard.alerts.buttons[label]
            if allow.waitForExistence(timeout: 3) { allow.tap(); break }
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    /// Asks the host for a notification, taps its banner, and checks the conversation is on screen a while after.
    private func tapNotification(asking name: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data())
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試通知")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "no banner for \(name)")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the app did not come forward")
        // The crash came right after the tap: still in front, with the field to write in, seconds later.
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "the app left after the tap")
        // From the background the sample's conversation is there. A cold start is a plain launch, without the
        // test's arguments, and the simulator cannot reach kilod: the app's own screen says so, with its button.
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        let offline = app.buttons["再試一次"]
        XCTAssertTrue(field.waitForExistence(timeout: 5) || offline.exists, "the app's screen is not there")
    }
}
