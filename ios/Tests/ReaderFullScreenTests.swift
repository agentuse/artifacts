import CoreGraphics
import XCTest
@testable import Artifacts

final class ReaderFullScreenTests: XCTestCase {
    func testOnlyTouchReadersOwnTheirInlineVideoControls() {
        #if targetEnvironment(macCatalyst)
        XCTAssertFalse(InlineVideo.Layout.reader.usesInlineControls)
        XCTAssertFalse(InlineVideo.Layout.markdown.usesInlineControls)
        #else
        XCTAssertTrue(InlineVideo.Layout.reader.usesInlineControls)
        XCTAssertTrue(InlineVideo.Layout.markdown.usesInlineControls)
        #endif
        XCTAssertFalse(InlineVideo.Layout.gallery.usesInlineControls)
        XCTAssertFalse(InlineVideo.Layout.tile.usesInlineControls)
    }

    func testButtonCentersKeepTheWholeButtonInsideTheReader() {
        let layout = ReaderFullScreenExitLayout(size: CGSize(width: 390, height: 800))

        XCTAssertGreaterThanOrEqual(ReaderFullScreenExitLayout.buttonSize, 44)
        XCTAssertEqual(layout.center(at: CGPoint(x: 1, y: 1)), CGPoint(x: 350, y: 760))
        XCTAssertEqual(layout.center(at: CGPoint(x: 0, y: 1)), CGPoint(x: 40, y: 760))
    }

    func testDragClampsLivePositionToTheVisibleBounds() {
        let layout = ReaderFullScreenExitLayout(size: CGSize(width: 390, height: 800))
        let original = CGPoint(x: 1, y: 1)

        let center = layout.center(at: original, translatedBy: CGSize(width: -500, height: 100))

        XCTAssertEqual(center, CGPoint(x: 40, y: 760))
        XCTAssertEqual(layout.fraction(at: center, preserving: original), CGPoint(x: 0, y: 1))
    }

    func testSavedPositionScalesWhenTheReaderResizes() {
        let portrait = ReaderFullScreenExitLayout(size: CGSize(width: 400, height: 800))
        let landscape = ReaderFullScreenExitLayout(size: CGSize(width: 800, height: 400))
        let original = CGPoint(x: 1, y: 1)

        let center = portrait.center(at: original, translatedBy: CGSize(width: -240, height: -540))
        let saved = portrait.fraction(at: center, preserving: original)

        XCTAssertEqual(saved, CGPoint(x: 0.25, y: 0.25))
        XCTAssertEqual(landscape.center(at: saved), CGPoint(x: 220, y: 120))
    }

    func testNarrowReaderPreservesTheSavedHorizontalPosition() {
        let layout = ReaderFullScreenExitLayout(size: CGSize(width: 60, height: 400))
        let original = CGPoint(x: 0.25, y: 1)

        let center = layout.center(at: original, translatedBy: CGSize(width: 50, height: -160))

        XCTAssertEqual(center, CGPoint(x: 30, y: 200))
        XCTAssertEqual(layout.fraction(at: center, preserving: original), CGPoint(x: 0.25, y: 0.5))
    }

    func testZoomToolbarKeepsTheBottomLeftDefaultAndDeflectsTheExitWhenDraggedOverIt() {
        let zoomToolbar = CGRect(x: 196, y: 738, width: 194, height: 50)
        let layout = ReaderFullScreenExitLayout(size: CGSize(width: 402, height: 800), reservedFrames: [zoomToolbar])
        let bottomLeft = CGPoint(x: 0, y: 1)

        XCTAssertEqual(layout.center(at: bottomLeft), CGPoint(x: 40, y: 760))
        XCTAssertEqual(
            layout.center(at: bottomLeft, translatedBy: CGSize(width: 360, height: 0)),
            CGPoint(x: 362, y: 706)
        )
    }

    func testSelectedCanvasMovesExitAboveTheExpandedToolbar() {
        let selectedToolbar = CGRect(x: 50, y: 738, width: 340, height: 50)
        let layout = ReaderFullScreenExitLayout(size: CGSize(width: 402, height: 800), reservedFrames: [selectedToolbar])
        let bottomLeft = CGPoint(x: 0, y: 1)

        XCTAssertEqual(layout.center(at: bottomLeft), CGPoint(x: 40, y: 706))
        XCTAssertEqual(
            layout.center(at: bottomLeft, translatedBy: CGSize(width: 0, height: -20)),
            CGPoint(x: 40, y: 686)
        )
    }

    func testShortCanvasKeepsTheExitBesideTheToolbar() {
        let selectedToolbar = CGRect(x: 368, y: 48, width: 340, height: 50)
        let layout = ReaderFullScreenExitLayout(size: CGSize(width: 720, height: 110), reservedFrames: [selectedToolbar])

        XCTAssertEqual(layout.center(at: CGPoint(x: 1, y: 1)), CGPoint(x: 336, y: 70))
    }

    func testNearestClearPointAvoidsOverlappingControls() {
        let leftControl = CGRect(x: 12, y: 12, width: 36, height: 210)
        let rightControl = CGRect(x: 120, y: 12, width: 240, height: 90)
        let layout = ReaderFullScreenExitLayout(size: CGSize(width: 400, height: 300), reservedFrames: [leftControl, rightControl])

        XCTAssertEqual(layout.center(at: CGPoint(x: 0, y: 0)), CGPoint(x: 80, y: 40))

        let overlappingControl = rightControl.offsetBy(dx: -20, dy: 0)
        let obstructed = ReaderFullScreenExitLayout(
            size: CGSize(width: 400, height: 300),
            reservedFrames: [leftControl, overlappingControl]
        )
        XCTAssertEqual(obstructed.center(at: CGPoint(x: 0, y: 0)), CGPoint(x: 80, y: 134))
    }
}
