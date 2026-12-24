import XCTest
@testable import Winnow

final class ZoomMathTests: XCTestCase {
    func testAPlaceIsFoundByDateWhenItsPhotoIsGone() {
        let dates = [90.0, 70, 70, 40, 10].map { Date(timeIntervalSince1970: $0) }
        func place(_ t: Double) -> Int? { GridMath.place(at: Date(timeIntervalSince1970: t), count: dates.count) { dates[$0] } }
        XCTAssertEqual(place(95), 0)
        XCTAssertEqual(place(70), 1)
        XCTAssertEqual(place(60), 3)
        XCTAssertEqual(place(10), 4)
        XCTAssertNil(place(5))
        XCTAssertNil(GridMath.place(at: dates[0], count: 0) { dates[$0] })
    }

    private let view = CGSize(width: 400, height: 800)
    private var fitted: CGSize { ZoomMath.fitted(CGSize(width: 6000, height: 4000), in: view) }

    func testAPhotoFitsTheNarrowSide() {
        XCTAssertEqual(fitted.width, 400, accuracy: 0.01)
        XCTAssertEqual(fitted.height, 266.67, accuracy: 0.01)
        XCTAssertEqual(ZoomMath.fitted(.zero, in: view), .zero)
    }

    func testTheSpotUnderTheFingerStaysThere() {
        // A spot in the picture is drawn at middle + spot * scale + offset.
        let finger = CGPoint(x: 300, y: 450)
        let start = CGSize(width: 20, height: -10)
        let moved = ZoomMath.offset(zoomingAt: finger, from: 1.5, start, to: 3, view: view)
        let spot = CGPoint(x: (finger.x - 200 - start.width) / 1.5, y: (finger.y - 400 - start.height) / 1.5)
        XCTAssertEqual(200 + spot.x * 3 + moved.width, finger.x, accuracy: 0.001)
        XCTAssertEqual(400 + spot.y * 3 + moved.height, finger.y, accuracy: 0.001)
    }

    func testAZoomedPhotoStopsAtItsEdges() {
        // 3x: 1200 x 800 on a 400 x 800 view, so 400 points of play sideways and none up or down.
        let far = ZoomMath.clamped(CGSize(width: 9000, height: 9000), scale: 3, fitted: fitted, view: view)
        XCTAssertEqual(far.width, 400, accuracy: 0.01)
        XCTAssertEqual(far.height, 0, accuracy: 0.01)
        // With a bar over the bottom 130 points, it can be pulled up by that much and no more.
        let up = ZoomMath.clamped(CGSize(width: 0, height: -9000), scale: 3, fitted: fitted, view: view, covered: 130)
        XCTAssertEqual(up.height, -130, accuracy: 0.01)
        let inside = CGSize(width: -120, height: 0)
        XCTAssertEqual(ZoomMath.clamped(inside, scale: 3, fitted: fitted, view: view), inside)
        XCTAssertEqual(ZoomMath.clamped(CGSize(width: 50, height: 50), scale: 1, fitted: fitted, view: view), .zero)
    }
}
