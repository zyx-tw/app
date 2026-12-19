import XCTest

/// A tap on a photo opens it full screen; its close button, a tap and a pull down each bring the chat back.
@MainActor
final class PreviewTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    /// Taps the photo in the middle of the screen: near the top the glass header lies over it and takes the tap.
    private func openPhoto(_ photo: XCUIElement, in app: XCUIApplication) {
        let height = app.windows.firstMatch.frame.height
        for _ in 0..<8 {
            let mid = photo.frame.midY
            if mid > 200, mid < height - 250 { break }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: mid < 200 ? 120 : -120)))
            sleep(1)
        }
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    func testThePhotoCloses() {
        continueAfterFailure = true
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let photo = app.buttons["放大圖片"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15), "no photo in the sample")
        sleep(2)
        snap(app, "1-chat")
        let close = app.buttons["關閉"]
        for (n, way) in ["button", "tap", "pull"].enumerated() {
            openPhoto(photo, in: app)
            XCTAssertTrue(close.waitForExistence(timeout: 5), "no close button on the photo (\(way))")
            sleep(2)
            snap(app, "\(n + 2)a-open-\(way)")
            switch way {
            case "button": close.tap()
            case "tap": app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            default:
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                    .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
            }
            sleep(2)
            snap(app, "\(n + 2)b-closed-\(way)")
            XCTAssertFalse(close.exists, "the photo is still up after \(way)")
            XCTAssertTrue(photo.isHittable, "the chat is not back after \(way)")
        }
    }
}
