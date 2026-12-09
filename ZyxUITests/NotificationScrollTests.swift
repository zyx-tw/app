import XCTest

/// A tap on a notification opens the conversation before its newest messages arrive: when they do, the end shows
/// them, the newest last and in sight.
///
/// Run with `scripts/zyx-push-tap-test.sh`, which answers the test's ask for a notification with `xcrun simctl push`.
@MainActor
final class NotificationScrollTests: XCTestCase {
    private var app: XCUIApplication { XCUIApplication(bundleIdentifier: "tw.zyx.app") }
    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }
    private var folder: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["ZYX_PUSH_ASK"] ?? "/tmp/zyx-push-ask")
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testTheNewestMessagesThatComeAfterTheTapAreInSight() {
        continueAfterFailure = true
        let app = app
        // The newest words reach the conversation 30 seconds after launch.
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleNotifications", "YES", "-remoteSampleLate", "30"]
        let launched = Date()
        app.launch()
        for label in ["Allow", "允許"] {
            let allow = springboard.alerts.buttons[label]
            if allow.waitForExistence(timeout: 3) { allow.tap(); break }
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCUIDevice.shared.press(.home)
        // The notification comes a few seconds before the words do.
        Thread.sleep(until: launched.addingTimeInterval(22))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("background").path, contents: Data())
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試通知")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "no banner")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertLessThan(Date().timeIntervalSince(launched), 30, "the tap came after the words")
        snap("1-opened")
        let newest = app.staticTexts["最新一則：都好了。"]
        XCTAssertTrue(newest.waitForExistence(timeout: 25), "the newest message never came")
        sleep(3)
        snap("2-arrived")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(newest.isHittable && window.contains(newest.frame), "the newest message is out of sight: \(newest.frame)")
    }

    /// The same from a cold start: the app was gone, as iOS often leaves it. The host's script keeps the sample on
    /// for that launch (`defaults write tw.zyx.app remoteSample`, `remoteSampleLate 8`), since a launch from a
    /// notification takes no arguments.
    func testTheNewestMessagesThatComeAfterAColdStartAreInSight() {
        continueAfterFailure = true
        let app = app
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleNotifications", "YES", "-remoteSampleLate", "0"]
        app.launch()
        for label in ["Allow", "允許"] {
            let allow = springboard.alerts.buttons[label]
            if allow.waitForExistence(timeout: 3) { allow.tap(); break }
        }
        // Read once, so the conversation is kept on the phone, then gone.
        sleep(4)
        app.terminate()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("cold").path, contents: Data())
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "測試通知")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "no banner")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        snap("cold-1-opened")
        let newest = app.staticTexts["最新一則：都好了。"]
        XCTAssertTrue(newest.waitForExistence(timeout: 25), "the newest message never came")
        sleep(3)
        snap("cold-2-arrived")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(newest.isHittable && window.contains(newest.frame), "the newest message is out of sight: \(newest.frame)")
    }
}
