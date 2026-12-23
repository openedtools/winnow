import XCTest
@testable import Winnow

final class PicksTests: XCTestCase {
    func testTappingTwiceLetsGo() {
        var p = Picks(4)
        p.toggle(7)
        XCTAssertEqual(p.ids, [4, 7])
        p.toggle(4)
        XCTAssertEqual(p.ids, [7])
    }

    func testARangeFollowsTheOrderOnScreenEitherWay() {
        let shown = [9, 3, 5, 1, 8]
        var p = Picks(1)
        p.extend(to: 3, in: shown)
        XCTAssertEqual(p.ids, [3, 5, 1])
        p.extend(to: 9, in: shown)
        XCTAssertEqual(p.ids, [9, 3, 5, 1])
    }

    func testARangeWithNothingTappedBeforeIsOnePhoto() {
        var p = Picks()
        p.extend(to: 5, in: [9, 3, 5])
        XCTAssertEqual(p.ids, [5])
        p.extend(to: 77, in: [9, 3, 5])
        XCTAssertEqual(p.ids, [5])
    }

    func testStartingFromTheFrame() {
        let shown = [9, 3, 5, 1, 8]
        XCTAssertEqual(Picks(from: 3, to: 1, in: shown).ids, [3, 5, 1])
        XCTAssertEqual(Picks(from: 1, to: 3, in: shown).ids, [3, 5, 1], "backwards too")
        XCTAssertEqual(Picks(from: nil, to: 1, in: shown).ids, [1])
        XCTAssertEqual(Picks(from: 77, to: 1, in: shown).ids, [1], "a hidden start picks nothing extra")
        var p = Picks(from: 3, to: 5, in: shown)
        p.extend(to: 8, in: shown)
        XCTAssertEqual(p.ids, [3, 5, 1, 8])
    }

    func testAFilterOnlyEverTakesPhotosAway() {
        var p = Picks(1)
        p.toggle(2)
        p.keep([2, 3, 4])
        XCTAssertEqual(p.ids, [2])
        p.keep([3, 4])
        XCTAssertTrue(p.ids.isEmpty)
    }

    func testSharedMarks() {
        let a = MarkState(label: 1, rating: 4, rejected: false), b = MarkState(label: 1, rating: 2, rejected: true)
        XCTAssertEqual(MarkState.shared(by: [a, b]), MarkState(label: 1, rating: 0, rejected: false))
        XCTAssertEqual(MarkState.shared(by: [b, b]), b)
        XCTAssertTrue(MarkState.shared(by: []).isEmpty)
    }

    func testTheStarFilterKeepsThatManyAndUp() {
        var photo = Photo(id: 0, url: URL(fileURLWithPath: "/x/A.ARW"), name: "A.ARW", stem: "A", fileSize: 1,
                          modified: Date(), isRAW: true)
        let filter = PhotoFilter(minRating: 4)
        XCTAssertTrue(filter.isActive)
        for (rating, shown) in [(0, false), (3, false), (4, true), (5, true)] {
            photo.rating = rating
            XCTAssertEqual(filter.matches(photo), shown, "\(rating) stars")
        }
    }
}
