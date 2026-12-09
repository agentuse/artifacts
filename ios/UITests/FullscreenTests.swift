import XCTest

final class FullscreenTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    func testHTMLArtifactPreservesInteractionAndState() throws {
        let app = try openArtifact("Fullscreen HTML fixture")
        let web = app.webViews.firstMatch
        let back = app.buttons["Back"]
        let enter = app.buttons["Full screen"]
        let exit = app.buttons["artifact-reader-exit"]

        incrementCounter(in: web, from: 0)
        assertReaderToolbar(in: app, enter: enter, back: back)
        attachScreenshot("HTML reader before fullscreen")

        enter.tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        assertTouchTarget(exit, label: "Exit full screen")
        XCTAssertFalse(back.isHittable)
        incrementCounter(in: web, from: 1)
        attachScreenshot("HTML fullscreen portrait")
        dragToOppositeCorner(exit, in: app, screenshot: "HTML fullscreen portrait after drag")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(exit.exists)
        incrementCounter(in: web, from: 2)
        attachScreenshot("HTML fullscreen landscape")
        verifyLandscapeReentry(enter: enter, exit: exit, back: back)
        XCTAssertTrue(web.buttons["Count: 3"].isHittable)
        attachScreenshot("HTML reader after exit")
    }

    func testCanvasPreservesBoardAndFrameInteraction() throws {
        let app = try openArtifact("Fullscreen canvas fixture")
        let web = app.webViews.firstMatch
        let back = app.buttons["Back"]
        let enter = app.buttons["Full screen"]
        let exit = app.buttons["artifact-reader-exit"]
        let zoom = web.buttons["Zoom in"]

        XCTAssertTrue(zoom.waitForExistence(timeout: 10))
        zoomIn(web)
        assertReaderToolbar(in: app, enter: enter, back: back)
        attachScreenshot("Canvas reader before fullscreen")

        enter.tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        assertTouchTarget(exit, label: "Exit full screen")
        XCTAssertFalse(back.isHittable)
        attachScreenshot("Canvas fullscreen portrait")
        zoomIn(web)
        XCTAssertTrue(exit.exists, controlsState(in: app))
        dragToOppositeCorner(exit, in: app, screenshot: "Canvas fullscreen portrait after drag")

        web.buttons["Fit page"].tap()
        let enterFrame = web.buttons["Show Counter frame full screen"]
        XCTAssertTrue(enterFrame.waitForExistence(timeout: 5))
        enterFrame.tap()
        let frameDialog = web.otherElements.matching(NSPredicate(format: "label BEGINSWITH %@", "Counter frame, full screen")).firstMatch
        incrementCounter(in: frameDialog, from: 0)
        attachScreenshot("Canvas frame fullscreen")
        frameDialog.buttons["Exit full screen"].tap()
        XCTAssertTrue(zoom.waitForExistence(timeout: 5))
        XCTAssertTrue(exit.exists)

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(exit.exists)
        zoomIn(web)
        attachScreenshot("Canvas fullscreen landscape")
        verifyLandscapeReentry(enter: enter, exit: exit, back: back)
        XCTAssertTrue(zoom.isHittable)
        attachScreenshot("Canvas reader after exit")
    }

    private func openArtifact(_ title: String) throws -> XCUIApplication {
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["ARTIFACTS_UI_TEST_SERVER"],
                                  "Start the isolated fixture with ios/UITests/run.sh")
        let app = XCUIApplication()
        app.launchArguments = [
            "-artifacts.baseURL", server,
            "-artifacts.tab", "artifacts",
            "-artifacts.feedLayout", "list"
        ]
        app.launch()

        let notificationPrompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if notificationPrompt.waitForExistence(timeout: 2) {
            notificationPrompt.buttons.firstMatch.tap()
        }

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
        return app
    }

    private func incrementCounter(in web: XCUIElement, from value: Int) {
        let counter = web.buttons["Count: \(value)"]
        XCTAssertTrue(counter.waitForExistence(timeout: 10))
        counter.tap()
        XCTAssertTrue(web.buttons["Count: \(value + 1)"].waitForExistence(timeout: 5))
    }

    private func zoomIn(_ web: XCUIElement) {
        let level = web.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "set to 100%")).firstMatch
        let before = level.label
        web.buttons["Zoom in"].tap()
        XCTAssertNotEqual(level.label, before)
    }

    private func assertTouchTarget(_ control: XCUIElement, label: String) {
        XCTAssertEqual(control.label, label)
        XCTAssertGreaterThanOrEqual(control.frame.width, 44)
        XCTAssertGreaterThanOrEqual(control.frame.height, 44)
    }

    private func assertReaderToolbar(in app: XCUIApplication, enter: XCUIElement, back: XCUIElement) {
        XCTAssertTrue(back.isHittable)
        XCTAssertTrue(enter.isHittable)
        assertTouchTarget(enter, label: "Full screen")
        // Back sits in the trailing rail when the Duo cover uses a vertical toolbar.
        if back.frame.midX > app.frame.midX {
            XCTAssertEqual(enter.frame.midX, back.frame.midX, accuracy: 4)
        }
    }

    private func dragToOppositeCorner(_ control: XCUIElement, in app: XCUIApplication, screenshot: String) {
        let start = control.frame
        let x = start.midX < app.frame.midX ? 0.86 : 0.14
        let y = start.midY < app.frame.midY ? 0.86 : 0.14
        let destination = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: destination)
        attachScreenshot(screenshot)
        XCTAssertTrue(control.exists, controlsState(in: app))
        XCTAssertGreaterThan(abs(control.frame.midX - start.midX), 40)
        XCTAssertGreaterThan(abs(control.frame.midY - start.midY), 40)
    }

    private func verifyLandscapeReentry(enter: XCUIElement, exit: XCUIElement, back: XCUIElement) {
        let position = exit.frame.origin
        exit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(enter.waitForExistence(timeout: 5))
        XCTAssertTrue(back.isHittable)

        enter.tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        XCTAssertEqual(exit.frame.minX, position.x, accuracy: 2)
        XCTAssertEqual(exit.frame.minY, position.y, accuracy: 2)
        XCTAssertFalse(back.isHittable)

        exit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(enter.waitForExistence(timeout: 5))
        XCTAssertTrue(back.isHittable)
        XCTAssertFalse(exit.exists)
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func controlsState(in app: XCUIApplication) -> String {
        let labels = ["Full screen", "artifact-reader-exit", "Back"]
        return labels.map { label in
            let control = app.buttons[label].firstMatch
            return "\(label): exists=\(control.exists) frame=\(control.frame) hittable=\(control.isHittable)"
        }.joined(separator: "\n")
    }
}
