import XCTest
@testable import Winnow

final class TakenTogetherTests: XCTestCase {
    private func shots(_ seconds: [Double?]) -> [(id: String, date: Date?)] {
        seconds.enumerated().map { ("\($0.offset)", $0.element.map { Date(timeIntervalSince1970: $0) }) }
    }
    private let reject = MarkState(label: nil, rating: 0, rejected: true)
    private let red = MarkState(label: 1, rating: 0, rejected: false)

    func testPhotosSecondsApartAreOneMoment() {
        let found = TakenTogether(shots([100, 98, 95, 60, 20, 19]))        // newest first, as the library is
        XCTAssertEqual(found.runs, [["0", "1", "2"], ["4", "5"]])
        XCTAssertEqual(found.count, 5)
        XCTAssertEqual(found.run(of: "1"), ["0", "1", "2"])
        XCTAssertEqual(found.run(of: "3"), [])
        XCTAssertEqual(TakenTogether(shots([19, 20, 60])).runs, [["0", "1"]])
    }

    func testJustOverTheGapIsAnotherMoment() {
        XCTAssertEqual(TakenTogether(shots([0, 3])).count, 2)
        XCTAssertEqual(TakenTogether(shots([0, 3.1])).count, 0)
        XCTAssertEqual(TakenTogether([]).count, 0)
    }

    func testAPhotoWithoutADateIsNeverTogether() {
        XCTAssertEqual(TakenTogether(shots([10, nil, 10])).runs, [])
        XCTAssertEqual(TakenTogether(shots([nil, nil])).runs, [])
    }

    func testKeepingRejectsOnlyTheUnmarkedOthers() {
        let found = TakenTogether(shots([1, 2, 3, 4, 90]))
        XCTAssertEqual(found.rejectable(keeping: "1", marks: ["2": red]), ["0", "3"])
        XCTAssertEqual(found.rejectable(keeping: "1", marks: ["1": reject]), [])
        XCTAssertEqual(found.rejectable(keeping: "1", marks: ["0": reject, "2": reject, "3": reject]), [])
        XCTAssertEqual(found.rejectable(keeping: "4", marks: [:]), [])
    }

    func testRejectingAllLeavesMarkedPhotosAlone() {
        let found = TakenTogether(shots([1, 2, 3, 90]))
        XCTAssertEqual(found.unmarked(with: "1", marks: [:]), ["0", "1", "2"])
        XCTAssertEqual(found.unmarked(with: "1", marks: ["0": red]), ["1", "2"])
        XCTAssertEqual(found.unmarked(with: "1", marks: ["1": reject]), ["0", "2"], "this one is rejected already")
        XCTAssertEqual(found.unmarked(with: "3", marks: [:]), [], "taken alone")
        XCTAssertEqual(TakenTogether.rejectAllTitle(2, of: 2), "Reject Both")
        XCTAssertEqual(TakenTogether.rejectAllTitle(5, of: 5), "Reject All 5")
        XCTAssertEqual(TakenTogether.rejectAllTitle(2, of: 3), "Reject 2 Unmarked")
    }

    func testDeletedPhotosLeaveTheirMoment() {
        var found = TakenTogether(shots([1, 2, 3, 50, 51]))
        found.remove(["1", "3"])
        XCTAssertEqual(found.runs, [["0", "2"]])
        XCTAssertEqual(found.run(of: "4"), [])
    }
}
