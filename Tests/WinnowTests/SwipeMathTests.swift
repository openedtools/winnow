import XCTest
@testable import Winnow

final class SwipeMathTests: XCTestCase {
    private func step(_ moved: CGFloat, flick: CGFloat, width: CGFloat = 400) -> Int {
        SwipeMath.step(moved: moved, flick: flick, width: width)
    }

    func testALongPullTurnsThePageEitherWay() {
        XCTAssertEqual(step(-200, flick: -200), 1)
        XCTAssertEqual(step(200, flick: 200), -1)
    }

    func testAShortQuickFlickCounts() {
        XCTAssertEqual(step(-30, flick: -300), 1)
    }

    func testASmallNudgeStays() {
        XCTAssertEqual(step(-40, flick: -60), 0)
        XCTAssertEqual(step(0, flick: 0), 0)
    }

    func testPulledBackAtTheEndStays() {
        XCTAssertEqual(step(-150, flick: 200), 0)
        XCTAssertEqual(step(-150, flick: -20), 0)
    }

    func testAWideScreenNeedsNoLongerPull() {
        XCTAssertEqual(step(-170, flick: -170, width: 1300), 1)
    }
}

final class GridMathTests: XCTestCase {
    private func row(_ at: Int, _ rows: Int, count: Int = 11) -> Int? { GridMath.row(from: at, by: rows, columns: 3, count: count) }

    func testMovesByARow() {
        XCTAssertEqual(row(1, 1), 4)
        XCTAssertEqual(row(4, -1), 1)
    }

    func testStaysOnTheFirstAndLastRow() {
        XCTAssertNil(row(2, -1))
        XCTAssertNil(row(9, 1))
    }

    func testDownIntoAShortLastRowLandsOnItsLastPhoto() {
        XCTAssertEqual(row(8, 1), 10)
    }

    func testAnEmptyGridGoesNowhere() {
        XCTAssertNil(row(0, 1, count: 0))
    }
}
