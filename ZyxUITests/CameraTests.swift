import XCTest

/// Take a photo: it waits above the field, where words can join it, and goes when the person sends it. The simulator
/// has no camera, so the sample hands over a made-up photo in its place.
@MainActor
final class CameraTests: XCTestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testAPhotoTakenWaitsInTheFieldAndGoes() {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-drafts", "{}"]
        app.launch()
        let add = app.buttons["附加檔案"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["送出"].isEnabled, "there is something to send before the photo")
        add.tap()
        let take = app.buttons["拍照"]
        XCTAssertTrue(take.waitForExistence(timeout: 5))
        snap(app, "camera-1-menu")
        take.tap()
        let photo = app.buttons["移除 照片"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5), "the photo is not in the field")
        snap(app, "camera-2-waits")
        let send = app.buttons["送出"]
        XCTAssertTrue(send.isEnabled, "the photo cannot be sent")
        send.tap()
        XCTAssertTrue(photo.waitForNonExistence(timeout: 10), "the photo was not sent")
        snap(app, "camera-3-sent")
    }
}
