import XCTest
@testable import Winnow

final class MarkFilterTests: XCTestCase {
    private let red = MarkState(label: 1, rating: 0, rejected: false)
    private let blueStars = MarkState(label: 5, rating: 4, rejected: false)
    private let stars = MarkState(label: nil, rating: 2, rejected: false)
    private let reject = MarkState(label: nil, rating: 0, rejected: true)
    private let redReject = MarkState(label: 1, rating: 0, rejected: true)
    private var all: [MarkState] { [red, blueStars, stars, reject, redReject, .none] }

    func testItShowsWhatIsPickedOut() {
        XCTAssertEqual(all.filter(MarkFilter().matches), [red, blueStars, redReject], "every photo with a color")
        XCTAssertEqual(all.filter(MarkFilter(colors: [.red]).matches), [red, redReject])
        XCTAssertEqual(all.filter(MarkFilter(colors: [.red, .blue]).matches), [red, blueStars, redReject])
        XCTAssertEqual(all.filter(MarkFilter(minRating: 2).matches), [blueStars, stars])
        XCTAssertEqual(all.filter(MarkFilter(colors: [.red], minRating: 2).matches), [])
    }

    func testTallyAndWhatClearingWouldChangeAgree() {
        let tally = MarkTally(all)
        XCTAssertEqual(tally.colors, [.red: 2, .blue: 1])
        XCTAssertEqual([tally.labeled, tally.starred, tally.rejected, tally.colorsOrStars, tally.marked], [3, 2, 2, 4, 5])
        for what in ClearMarks.allCases {
            XCTAssertEqual(what.count(in: tally), all.filter { what.applied(to: $0) != $0 }.count, what.rawValue)
            XCTAssertEqual(what.count(in: MarkTally(all.map(what.applied))), 0, what.rawValue)
        }
        XCTAssertEqual(ClearMarks.rejects.applied(to: redReject), red)
        XCTAssertEqual(ClearMarks.colorsAndStars.applied(to: redReject), reject)
    }
}

final class ClearMarksTests: CullingTestCase {
    func testClearingReachesHiddenPhotosAndOneUndoBringsAllBack() throws {
        let lib = library(try shoot(4, in: dir))
        lib.setLabel(.red)
        lib.setSelection([1], cursor: 1); lib.toggleReject()
        lib.setSelection([2], cursor: 2); lib.setRating(3)
        let before = lib.photos.map(\.markState)
        lib.toggleColorFilter(.red)
        lib.clearMarks(.everything)
        XCTAssertTrue(lib.photos.allSatisfy { $0.markState.isEmpty })
        XCTAssertNil(sidecar(lib.photos[0])?.label)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lib.photos[1].url.path))
        lib.undo()
        XCTAssertEqual(lib.photos.map(\.markState), before)
        lib.clearMarks(.rejects)
        XCTAssertEqual(lib.photos.map(\.markState), [before[0], .none, before[2], .none])
    }
}
