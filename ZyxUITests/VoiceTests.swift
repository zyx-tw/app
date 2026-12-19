import XCTest

/// Hold to talk: the words land in the field, after what it holds, and wait there. The simulator has no recognizer,
/// so the sample says made-up words.
@MainActor
final class VoiceTests: ZyxUITestCase {
    private let said = "明天下午三點提醒我開會"

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func open() -> (app: XCUIApplication, field: XCUIElement, microphone: XCUIElement) {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleVoice", said, "-drafts", "{}"]
        app.launch()
        let microphone = app.buttons["語音輸入"]
        XCTAssertTrue(microphone.waitForExistence(timeout: 15))
        return (app, app.textViews["傳訊息"], microphone)
    }

    func testHeldWordsLandInTheFieldAndWait() {
        let (app, field, microphone) = open()
        snap(app, "voice-1-idle")
        microphone.press(forDuration: 2)
        let words = NSPredicate(format: "value == %@", said)
        wait(for: [expectation(for: words, evaluatedWith: field)], timeout: 5)
        snap(app, "voice-2-words")
        XCTAssertTrue(app.buttons["送出"].isEnabled, "the words cannot be sent")
        // Typed after, said after: both stay.
        // After the last word: a tap in the middle would put the caret there.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        field.typeText("，")
        microphone.press(forDuration: 1)
        wait(for: [expectation(for: NSPredicate(format: "value == %@", said + "，" + said), evaluatedWith: field)], timeout: 5)
        snap(app, "voice-3-twice")
        XCTAssertFalse(app.staticTexts[said].exists, "the words were sent")
    }

    /// The finger may wander while it holds: no sidebar, no page.
    func testAWanderingFingerOpensNothing() {
        let (app, field, microphone) = open()
        let start = microphone.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for dx in [120.0, -200.0] {
            start.press(forDuration: 0.8, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)))
            XCTAssertTrue(microphone.waitForExistence(timeout: 2))
            XCTAssertTrue(microphone.isHittable, "the drag opened something over the conversation")
        }
        XCTAssertTrue((field.value as? String)?.contains(said) == true)
        snap(app, "voice-4-wandered")
    }
}
