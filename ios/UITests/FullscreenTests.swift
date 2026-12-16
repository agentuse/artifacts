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
        let enter = app.buttons["artifact-reader-enter"]
        let exit = app.buttons["artifact-reader-exit"]

        incrementCounter(in: web, from: 0)
        assertReaderToolbar(in: app, enter: enter, back: back)
        if app.frame.width >= 400 && back.frame.midX < app.frame.midX {
            assertDirectReaderActions(in: app)
            let title = app.staticTexts["artifact-reader-title"]
            XCTAssertEqual(title.label, "Fullscreen HTML fixture")
            XCTAssertEqual(title.frame.midY, back.frame.midY, accuracy: 12)
        }
        attachScreenshot("HTML reader before fullscreen")

        enter.tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        assertTouchTarget(exit, label: "Exit reader full screen")
        XCTAssertFalse(back.isHittable)
        incrementCounter(in: web, from: 1)
        attachScreenshot("HTML fullscreen portrait")
        dragToOppositeCorner(exit, in: app, screenshot: "HTML fullscreen portrait after quick drag")
        dragToOppositeCorner(exit, in: app, hold: 1.2, screenshot: "HTML fullscreen portrait after held drag")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(exit.exists)
        incrementCounter(in: web, from: 2)
        attachScreenshot("HTML fullscreen landscape")
        verifyLandscapeReentry(enter: enter, exit: exit, back: back)
        XCTAssertTrue(web.buttons["Count: 3"].isHittable)
        attachScreenshot("HTML reader after exit")
        verifyDraw(in: app, web: web)
    }

    func testCanvasPreservesBoardAndFrameInteraction() throws {
        let app = try openArtifact("Fullscreen canvas fixture")
        let web = app.webViews.firstMatch
        let back = app.buttons["Back"]
        let enter = app.buttons["artifact-reader-enter"]
        let exit = app.buttons["artifact-reader-exit"]
        let zoom = web.buttons["Zoom in"]

        XCTAssertTrue(zoom.waitForExistence(timeout: 10))
        zoomIn(web)
        assertReaderToolbar(in: app, enter: enter, back: back)
        let portraitSize = app.frame.size
        let hasNotchedPhoneInsets = portraitSize == CGSize(width: 402, height: 874)
        let usesCoverRail = back.frame.midX > app.frame.midX
        attachScreenshot("Canvas reader before fullscreen")

        enter.tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        assertTouchTarget(exit, label: "Exit reader full screen")
        XCTAssertFalse(back.isHittable)
        attachScreenshot("Canvas fullscreen portrait")
        assertCanvasChromeFits(in: app, web: web, hasNotchedPhoneInsets: hasNotchedPhoneInsets, usesCoverRail: usesCoverRail)
        let frameLabel = web.buttons["Show Counter frame full screen"]
        XCTAssertTrue(frameLabel.isHittable)
        frameLabel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: -32, dy: 60)).tap()
        XCTAssertTrue(web.buttons["Zoom to frame"].exists)
        zoomIn(web)
        XCTAssertTrue(exit.exists, controlsState(in: app))
        let fit = web.buttons["Fit page"]
        placeExitOverFitAndVerifyFitStillWorks(exit: exit, fit: fit, web: web)

        let farEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.55))
        drag(exit, to: farEdge)
        XCTAssertTrue(exit.exists)
        XCTAssertGreaterThan(exit.frame.maxX, app.frame.maxX - 70)
        XCTAssertLessThanOrEqual(exit.frame.maxX, app.frame.maxX - 12)
        attachScreenshot("Canvas reader exit at far right")

        let readerExitPosition = exit.frame.origin
        let enterFrame = web.buttons["Zoom to frame"]
        XCTAssertTrue(enterFrame.waitForExistence(timeout: 5))
        enterFrame.tap()
        assertArtboardFullScreen(in: app, web: web, exit: exit)
        incrementCounter(in: web, from: 0)
        exit.tap()
        XCTAssertTrue(zoom.waitForExistence(timeout: 5))
        XCTAssertEqual(exit.label, "Exit reader full screen")
        XCTAssertEqual(exit.frame.minX, readerExitPosition.x, accuracy: 2)
        XCTAssertEqual(exit.frame.minY, readerExitPosition.y, accuracy: 2)
        XCTAssertTrue(enterFrame.isHittable)
        // Like video time, the live document's state must survive moving
        // between the board and the expanded view of this same frame.
        enterFrame.tap()
        XCTAssertTrue(web.buttons["Count: 1"].waitForExistence(timeout: 5))
        exit.tap()
        XCTAssertTrue(zoom.waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(exit.exists)
        zoomIn(web)
        attachScreenshot("Canvas fullscreen landscape")
        assertCanvasChromeFits(in: app, web: web, hasNotchedPhoneInsets: hasNotchedPhoneInsets, usesCoverRail: usesCoverRail)
        verifyLandscapeReentry(enter: enter, exit: exit, back: back)
        XCTAssertTrue(zoom.isHittable)
        attachScreenshot("Canvas reader after exit")
    }

    func testArtboardsFillScreenAndReturnToTheSameCanvas() throws {
        let app = try openArtifact("Fullscreen canvas fixture")
        let web = app.webViews.firstMatch
        let exit = app.buttons["artifact-reader-exit"]
        let back = app.buttons["Back"]
        let counterFrame = web.buttons["Show Counter frame full screen"]
        XCTAssertTrue(counterFrame.waitForExistence(timeout: 10))
        zoomIn(web)
        let boardZoom = zoomLevel(in: web).label
        let counterFramePosition = counterFrame.frame
        attachScreenshot("Two artboards on the canvas")

        counterFrame.tap()
        assertArtboardFullScreen(in: app, web: web, exit: exit)
        let bottomLeft = exit.frame
        let zoom = web.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "fit to screen")).firstMatch
        let nextFrame = web.buttons["Next frame"]
        let previousFrame = web.buttons["Previous frame"]
        XCTAssertTrue(zoom.waitForExistence(timeout: 5))
        XCTAssertTrue(web.staticTexts["1 of 2"].exists)
        XCTAssertTrue(nextFrame.isEnabled)
        XCTAssertFalse(previousFrame.isEnabled)
        XCTAssertFalse(zoom.frame.intersects(exit.frame))
        incrementCounter(in: web, from: 0)
        attachScreenshot("Counter artboard before pinch")

        let originalZoom = zoom.label
        let nextFramePosition = nextFrame.frame
        web.pinch(withScale: 2, velocity: 1)
        let magnified = NSPredicate(format: "label != %@", originalZoom)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: magnified, object: zoom)], timeout: 5), .completed)
        XCTAssertEqual(nextFrame.frame.minX, nextFramePosition.minX, accuracy: 2)
        XCTAssertEqual(nextFrame.frame.minY, nextFramePosition.minY, accuracy: 2)
        XCTAssertEqual(nextFrame.frame.width, nextFramePosition.width, accuracy: 2)
        XCTAssertEqual(exit.frame, bottomLeft)
        attachScreenshot("Counter artboard after pinch")

        zoom.tap()
        XCTAssertEqual(zoom.label, originalZoom)
        XCTAssertTrue(web.buttons["Count: 1"].isHittable)
        nextFrame.tap()
        XCTAssertTrue(web.staticTexts["Canvas overview"].waitForExistence(timeout: 5))
        XCTAssertTrue(web.staticTexts["2 of 2"].exists)
        XCTAssertTrue(previousFrame.isEnabled)
        XCTAssertFalse(nextFrame.isEnabled)
        previousFrame.tap()
        XCTAssertTrue(web.buttons["Count: 0"].waitForExistence(timeout: 5))

        dragToOppositeCorner(exit, in: app, screenshot: "Counter artboard with relocated exit")
        let resetExit = app.coordinate(withNormalizedOffset: CGVector(
            dx: (bottomLeft.midX - app.frame.minX) / app.frame.width,
            dy: (bottomLeft.midY - app.frame.minY) / app.frame.height
        ))
        drag(exit, to: resetExit)
        XCTAssertEqual(exit.frame.minX, bottomLeft.minX, accuracy: 4)
        XCTAssertEqual(exit.frame.minY, bottomLeft.minY, accuracy: 4)
        web.pinch(withScale: 2, velocity: 1)
        XCTAssertNotEqual(zoom.label, originalZoom)
        exit.tap()

        XCTAssertTrue(exit.waitForNonExistence(timeout: 5))
        XCTAssertTrue(back.isHittable)
        XCTAssertEqual(zoomLevel(in: web).label, boardZoom)
        XCTAssertEqual(counterFrame.frame.minX, counterFramePosition.minX, accuracy: 2)
        XCTAssertEqual(counterFrame.frame.minY, counterFramePosition.minY, accuracy: 2)

        let overview = web.buttons["Overview frame"]
        if !overview.exists { web.buttons["Board"].tap() }
        overview.tap()
        assertArtboardFullScreen(in: app, web: web, exit: exit)
        XCTAssertTrue(web.staticTexts["Canvas overview"].isHittable)
        attachScreenshot("Overview artboard fills the iPhone")
        XCUIDevice.shared.orientation = .landscapeLeft
        assertArtboardFullScreen(in: app, web: web, exit: exit)
        attachScreenshot("Overview artboard fills the iPhone in landscape")
        XCUIDevice.shared.orientation = .portrait

        web.links["Open interactive counter"].tap()
        XCTAssertTrue(web.buttons["Count: 0"].waitForExistence(timeout: 5))
        assertArtboardFullScreen(in: app, web: web, exit: exit)
        exit.tap()

        XCTAssertTrue(exit.waitForNonExistence(timeout: 5))
        XCTAssertTrue(back.isHittable)
        XCTAssertTrue(overview.isHittable)
        XCTAssertEqual(zoomLevel(in: web).label, boardZoom)
        XCTAssertEqual(counterFrame.frame.minX, counterFramePosition.minX, accuracy: 2)
        XCTAssertEqual(counterFrame.frame.minY, counterFramePosition.minY, accuracy: 2)
        attachScreenshot("Original canvas restored after the artboards")
    }

    func testHardwareArrowFromAnArtboardTextField() throws {
        let app = try openArtifact("Fullscreen canvas fixture")
        let web = app.webViews.firstMatch
        let counterFrame = web.buttons["Show Counter frame full screen"]
        XCTAssertTrue(counterFrame.waitForExistence(timeout: 10))
        counterFrame.tap()

        let titleField = web.textFields["Counter label"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.tap()
        // A cold simulator can still be bringing up the input session when
        // the tap returns. A connected hardware keyboard may keep it hidden.
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 4)
        let valueBeforeTyping = titleField.value as? String
        titleField.typeKey(XCUIKeyboardKey(rawValue: "x"), modifierFlags: [])
        let deliveredHardwareKey = titleField.value as? String != valueBeforeTyping
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4" {
            try XCTSkipUnless(deliveredHardwareKey, "Duo simulator did not deliver a hardware character to the focused artboard field")
        }
        #endif
        XCTAssertTrue(deliveredHardwareKey)
        titleField.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(web.staticTexts["Canvas overview"].waitForExistence(timeout: 5))
    }

    func testVideoFileReturnsToExpandedReader() throws {
        let app = try openArtifact("Video file fixture")
        app.buttons["artifact-reader-enter"].tap()
        try verifyVideo(in: app, name: "File")
        XCTAssertTrue(app.buttons["artifact-reader-exit"].waitForExistence(timeout: 4))
        app.buttons["artifact-reader-exit"].tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 4))
    }

    func testVideoMarkdown() throws {
        let app = try openArtifact("Video Markdown fixture")
        try verifyVideo(in: app, name: "Markdown")
    }

    private func verifyVideo(in app: XCUIApplication, name: String) throws {
        let slider = app.sliders["Playback position"]
        XCTAssertTrue(slider.waitForExistence(timeout: 6))
        let picture = app.descendants(matching: .any)["inline-video-surface"].firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 5))
        let expand = app.buttons["video-enter-full-screen"]
        let play = app.buttons["Play"]
        let pause = app.buttons["Pause"]
        let tapPicture = picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let dismissOptions = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06))
        assertInlineVideoControls(in: app, playing: false)
        attachScreenshot(name + " inline paused")
        tapPicture.tap()
        assertInlineVideoControls(in: app, playing: false)
        attachScreenshot(name + " inline paused after tap")

        app.buttons["Mute"].tap()
        XCTAssertTrue(app.buttons["Unmute"].waitForExistence(timeout: 4))
        app.buttons["Unmute"].tap()
        app.buttons["Playback options"].tap()
        let skipForward = app.buttons["Forward 10 seconds"]
        XCTAssertTrue(skipForward.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Back 10 seconds"].isHittable)
        XCTAssertTrue(app.segmentedControls.firstMatch.isHittable)
        attachScreenshot(name + " inline options")
        skipForward.tap()
        dismissOptions.tap()
        XCTAssertTrue(expand.isHittable)
        XCTAssertGreaterThanOrEqual(try playbackSeconds(slider), 9)
        slider.adjust(toNormalizedSliderPosition: 0.3)
        let pausedAt = try playbackSeconds(slider)
        XCTAssertGreaterThan(pausedAt, 0)
        expand.tap()
        verifyNativeFullScreen(in: app, name: name, playing: false)
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(try playbackSeconds(slider), pausedAt, accuracy: 1)

        app.buttons["Playback options"].tap()
        let skipBack = app.buttons["Back 10 seconds"]
        XCTAssertTrue(skipBack.waitForExistence(timeout: 4))
        skipBack.tap()
        if pausedAt > 10 { skipBack.tap() }
        dismissOptions.tap()
        XCTAssertEqual(try playbackSeconds(slider), 0)
        play.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 4))
        tapPicture.tap()
        assertInlineVideoControls(in: app, playing: true)
        attachScreenshot(name + " inline playing")
        pause.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        play.tap()
        let before = try playbackSeconds(slider)
        expand.tap()
        verifyNativeFullScreen(in: app, name: name, playing: true)
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(try playbackSeconds(slider), before)
        assertInlineVideoControls(in: app, playing: true)
        attachScreenshot(name + " restored")
    }

    private func assertInlineVideoControls(in app: XCUIApplication, playing: Bool) {
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label IN %@", ["Play", "Pause"])).count, 1)
        XCTAssertTrue(app.buttons[playing ? "Pause" : "Play"].isHittable)
        XCTAssertEqual(app.sliders.matching(identifier: "Playback position").count, 1)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label IN %@", ["Mute", "Unmute"])).count, 1)
        XCTAssertTrue(app.buttons["video-enter-full-screen"].isHittable)
        XCTAssertFalse(app.buttons["Fullscreen Button"].exists)
        XCTAssertFalse(app.buttons["Play/Pause"].exists)
    }

    private func verifyNativeFullScreen(in app: XCUIApplication, name: String, playing: Bool) {
        let reveal = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let close = app.buttons["Close Button"].firstMatch
        if !close.waitForExistence(timeout: 1) { reveal.tap() }
        XCTAssertTrue(close.exists || close.waitForExistence(timeout: 3))
        attachScreenshot(name + (playing ? " full screen playing controls" : " full screen paused controls"))
        XCTAssertEqual(app.buttons.matching(identifier: "Close Button").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "Play/Pause").count, 1)
        XCTAssertEqual(app.buttons["Play/Pause"].firstMatch.label, playing ? "Pause" : "Play")
        XCTAssertFalse(app.buttons["video-enter-full-screen"].exists && app.buttons["video-enter-full-screen"].isHittable)
        XCTAssertFalse(app.sliders["Playback position"].exists && app.sliders["Playback position"].isHittable)
        if playing {
            XCTAssertTrue(close.waitForNonExistence(timeout: 8))
            XCTAssertFalse(app.buttons["Play/Pause"].exists)
            attachScreenshot(name + " full screen playing hidden")
            reveal.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 3))
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 4))
    }

    func testVideoHTML() throws {
        let app = try openArtifact("Video HTML fixture")
        app.buttons["artifact-reader-enter"].tap()
        try verifyWebVideo(in: app, name: "HTML")
    }

    func testVideoCanvas() throws {
        let app = try openArtifact("Video canvas fixture")
        let frame = app.webViews.buttons["Show Test pattern full screen"]
        XCTAssertTrue(frame.waitForExistence(timeout: 8))
        frame.tap()
        try verifyWebVideo(in: app, name: "Canvas")
    }

    private func verifyWebVideo(in app: XCUIApplication, name: String) throws {
        let buttons = app.webViews.buttons
        let play = buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 6))
        attachScreenshot(name + " inline paused")
        play.tap()
        let clip = app.webViews.otherElements.matching(NSPredicate(format: "label BEGINSWITH 'Test clip'")).firstMatch
        let expand = buttons["Enter Full Screen"].firstMatch
        if !expand.waitForExistence(timeout: 1) {
            clip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        XCTAssertTrue(expand.waitForExistence(timeout: 3))
        XCTAssertEqual(buttons.matching(identifier: "Enter Full Screen").count, 1)
        let before = try playbackSeconds(clip)
        XCTAssertGreaterThan(before, 0)
        attachScreenshot(name + " inline")
        expand.tap()
        verifyNativeFullScreen(in: app, name: name, playing: true)
        XCTAssertTrue(clip.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(try playbackSeconds(clip), before)
        attachScreenshot(name + " restored")
        let readerExit = app.buttons["artifact-reader-exit"]
        XCTAssertTrue(readerExit.waitForExistence(timeout: 5))
        readerExit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
    }

    // Both the native slider ("3 of 24 seconds") and the short WebKit
    // fixture ("3 seconds") expose elapsed seconds as the first number.
    private func playbackSeconds(_ element: XCUIElement) throws -> Int {
        let value = try XCTUnwrap(element.value as? String)
        return try XCTUnwrap(Int(value.prefix(while: { $0.isNumber })), value)
    }

    func testVideoInbox() throws {
        try verifyInboxVideo(title: "Inbox video fixture", name: "Inbox", clipCount: 1)
    }

    func testVideoInboxTiles() throws {
        try verifyInboxVideo(title: "Inbox video tiles fixture", name: "Inbox tiles", clipCount: 2)
    }

    private func verifyInboxVideo(title fixtureTitle: String, name: String, clipCount: Int) throws {
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["ARTIFACTS_UI_TEST_SERVER"])
        let app = XCUIApplication()
        app.launchArguments = ["-artifacts.baseURL", server, "-artifacts.tab", "inbox"]
        app.launch()
        let title = app.staticTexts[fixtureTitle].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        let players = app.otherElements.matching(identifier: "inline-video")
        let player = players.firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        XCTAssertEqual(players.count, clipCount)
        let expand = player.buttons["Fullscreen Button"].firstMatch
        let tapPicture = player.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        if !expand.waitForExistence(timeout: 1) { tapPicture.tap() }
        XCTAssertTrue(expand.waitForExistence(timeout: 3))
        XCTAssertEqual(player.buttons.matching(identifier: "Fullscreen Button").count, 1)
        XCTAssertFalse(app.buttons["video-enter-full-screen"].exists)
        attachScreenshot(name + " inline paused")
        expand.tap()
        verifyNativeFullScreen(in: app, name: name, playing: false)
        XCTAssertTrue(player.waitForExistence(timeout: 4))
        let playPause = player.buttons["Play/Pause"].firstMatch
        if !playPause.waitForExistence(timeout: 1) { tapPicture.tap() }
        XCTAssertTrue(playPause.waitForExistence(timeout: 3))
        playPause.tap()
        XCTAssertTrue(expand.waitForNonExistence(timeout: 1), "Controls still cover the picture after Play")
        attachScreenshot(name + " inline just started")
        // Beside the buttons: in a small tile, Play's touch area reaches well past its circle.
        let besideButtons = player.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5))
        besideButtons.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 2))
        XCTAssertEqual(playPause.label, "Pause")
        besideButtons.tap()
        XCTAssertTrue(expand.waitForNonExistence(timeout: 1), "A tap beside the buttons did not hide the controls")
        tapPicture.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 2))
        attachScreenshot(name + " inline playing")
        XCTAssertTrue(expand.waitForNonExistence(timeout: 7))
        attachScreenshot(name + " inline playing hidden")
        tapPicture.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 3))
        expand.tap()
        verifyNativeFullScreen(in: app, name: name, playing: true)
        XCTAssertTrue(player.waitForExistence(timeout: 4))
        attachScreenshot(name + " restored")
        XCTAssertTrue(title.waitForExistence(timeout: 4))
    }

    private func assertArtboardFullScreen(in app: XCUIApplication, web: XCUIElement, exit: XCUIElement) {
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        let frameExit = app.buttons.matching(NSPredicate(format: "label == %@", "Exit frame full screen"))
        XCTAssertTrue(frameExit.firstMatch.waitForExistence(timeout: 5))
        assertTouchTarget(exit, label: "Exit frame full screen")
        XCTAssertEqual(frameExit.count, 1)
        XCTAssertFalse(app.buttons["Back"].isHittable)
        XCTAssertFalse(web.buttons["Fit page"].isHittable)
        XCTAssertLessThan(exit.frame.midX, app.frame.midX)
        XCTAssertGreaterThan(exit.frame.midY, app.frame.midY)
        XCTAssertEqual(web.frame.minX, app.frame.minX, accuracy: 2)
        XCTAssertEqual(web.frame.minY, app.frame.minY, accuracy: 2)
        XCTAssertEqual(web.frame.maxX, app.frame.maxX, accuracy: 2)
        XCTAssertEqual(web.frame.maxY, app.frame.maxY, accuracy: 2)
    }

    private func openArtifact(_ title: String) throws -> XCUIApplication {
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["ARTIFACTS_UI_TEST_SERVER"],
                                  "Start the isolated fixture with ios/UITests/run.sh")
        let app = XCUIApplication()
        app.launchArguments = [
            "-artifacts.baseURL", server,
            "-artifacts.tab", "artifacts",
            "-artifacts.feedLayout", "list",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"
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
        let level = zoomLevel(in: web)
        let before = level.label
        web.buttons["Zoom in"].tap()
        XCTAssertNotEqual(level.label, before)
    }

    private func zoomLevel(in web: XCUIElement) -> XCUIElement {
        web.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "set to 100%")).firstMatch
    }

    private func placeExitOverFitAndVerifyFitStillWorks(exit: XCUIElement, fit: XCUIElement, web: XCUIElement) {
        let level = zoomLevel(in: web)
        let before = level.label
        drag(exit, to: fit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertTrue(exit.exists)
        attachScreenshot("Canvas exit after dragging onto Fit page")
        fit.tap()
        XCTAssertTrue(exit.exists)
        XCTAssertNotEqual(level.label, before)
    }

    private func verifyDraw(in app: XCUIApplication, web: XCUIElement) {
        let draw = app.buttons["Draw on it for the agent"]
        if app.frame.width > app.frame.height {
            assertDirectReaderActions(in: app)
        }
        if !draw.isHittable { app.buttons["More"].tap() }
        draw.tap()
        XCTAssertTrue(app.navigationBars["Draw on it"].waitForExistence(timeout: 5))
        attachScreenshot("Draw captures reader content after fullscreen")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(web.buttons["Count: 3"].waitForExistence(timeout: 5))
    }

    private func assertDirectReaderActions(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Pin to top of feed"].isHittable)
        XCTAssertTrue(app.buttons["Draw on it for the agent"].isHittable)
        XCTAssertTrue(app.buttons["Open in the viewer"].isHittable || app.links["Open in the viewer"].isHittable)
        XCTAssertTrue(app.buttons["Share the viewer link"].isHittable)
    }

    private func assertCanvasChromeFits(
        in app: XCUIApplication, web: XCUIElement, hasNotchedPhoneInsets: Bool, usesCoverRail: Bool
    ) {
        let screen = app.frame
        let panel = web.buttons["Board"].frame
        let fit = web.buttons["Fit page"].frame
        let landscape = screen.width > screen.height
        // The 402 × 874 iPhone fixture has cutout and home indicator insets.
        // Other simulators still need the web controls' ordinary margins.
        let minimumSideInset: CGFloat = hasNotchedPhoneInsets && landscape ? 40 : 12
        let minimumTopInset: CGFloat = hasNotchedPhoneInsets && !landscape ? 60 : 12
        let minimumBottomInset: CGFloat = (hasNotchedPhoneInsets || usesCoverRail) && !landscape ? 36 : 12
        print("Canvas control margins in \(screen.size): Board left \(panel.minX - screen.minX), top \(panel.minY - screen.minY); Fit right \(screen.maxX - fit.maxX), bottom \(screen.maxY - fit.maxY)")
        XCTAssertGreaterThanOrEqual(panel.minX - screen.minX, minimumSideInset, "Board panel is too close to the screen edge")
        XCTAssertGreaterThanOrEqual(panel.minY - screen.minY, minimumTopInset, "Board panel overlaps the top safe area")
        XCTAssertGreaterThanOrEqual(screen.maxX - fit.maxX, minimumSideInset, "Fit page is too close to the screen edge")
        XCTAssertGreaterThanOrEqual(screen.maxY - fit.maxY, minimumBottomInset, "Fit page overlaps the bottom safe area")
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

    private func dragToOppositeCorner(_ control: XCUIElement, in app: XCUIApplication, hold: TimeInterval = 0.1, screenshot: String) {
        let start = control.frame
        let x = start.midX < app.frame.midX ? 0.86 : 0.14
        let y = start.midY < app.frame.midY ? 0.86 : 0.14
        let destination = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        drag(control, to: destination, hold: hold)
        attachScreenshot(screenshot)
        XCTAssertTrue(control.exists, controlsState(in: app))
        XCTAssertGreaterThan(abs(control.frame.midX - start.midX), 40)
        XCTAssertGreaterThan(abs(control.frame.midY - start.midY), 40)
    }

    private func drag(_ control: XCUIElement, to destination: XCUICoordinate, hold: TimeInterval = 0.1) {
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: hold, thenDragTo: destination)
    }

    private func verifyLandscapeReentry(enter: XCUIElement, exit: XCUIElement, back: XCUIElement) {
        let position = exit.frame.origin
        exit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(exit.waitForNonExistence(timeout: 5), "Reader exit did not restore chrome")
        XCTAssertTrue(enter.waitForExistence(timeout: 5))
        XCTAssertTrue(back.isHittable)

        enter.tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        XCTAssertEqual(exit.frame.minX, position.x, accuracy: 2)
        XCTAssertEqual(exit.frame.minY, position.y, accuracy: 2)
        XCTAssertFalse(back.isHittable)

        exit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(exit.waitForNonExistence(timeout: 5), "Reader exit did not restore chrome after re-entry")
        XCTAssertTrue(enter.waitForExistence(timeout: 5))
        XCTAssertTrue(back.isHittable)
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func controlsState(in app: XCUIApplication) -> String {
        let labels = ["artifact-reader-enter", "artifact-reader-exit", "Back"]
        return labels.map { label in
            let control = app.buttons[label].firstMatch
            return "\(label): exists=\(control.exists) frame=\(control.frame) hittable=\(control.isHittable)"
        }.joined(separator: "\n")
    }
}
