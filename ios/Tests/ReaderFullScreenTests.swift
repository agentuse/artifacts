import XCTest
@testable import Artifacts

final class ReaderFullScreenTests: XCTestCase {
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
}
