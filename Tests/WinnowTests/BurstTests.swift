import XCTest
@testable import Winnow

final class BurstTests: TempDirTestCase {
    /// One photo per number: the second it was taken, or nil when the file didn't say.
    private func library(_ seconds: [Double?], advance: Bool = false) -> Library {
        Pref.register()
        UserDefaults.standard.set(false, forKey: "writeSidecars")
        UserDefaults.standard.set(advance, forKey: "advanceAfterLabel")
        let lib = Library()
        lib.photos = seconds.indices.map { photo($0) }
        for (i, s) in seconds.enumerated() { lib.photos[i].captured = s.map { Date(timeIntervalSince1970: $0) } }
        lib.rebuildVisible(preserveCursor: false)
        lib.setSelection([0], cursor: 0)
        return lib
    }
    override func tearDownWithError() throws {
        for key in ["writeSidecars", "advanceAfterLabel"] { UserDefaults.standard.removeObject(forKey: key) }
        try super.tearDownWithError()
    }

    func testShotsWithoutAPauseAreOneBurst() {
        let lib = library([0, 10, 10, 11, 11, 12, 14, 15])
        XCTAssertEqual(lib.burst(around: 3), [1, 2, 3, 4, 5])
        XCTAssertEqual(lib.burst(around: 0), [], "on its own")
        XCTAssertEqual(lib.burst(around: 6), [], "two shots are not a burst")
    }

    func testAShotWithoutATimeEndsABurst() {
        let lib = library([10, 10, 10, nil, 10, 10, 10])
        XCTAssertEqual(lib.burst(around: 1), [0, 1, 2])
        XCTAssertEqual(lib.burst(around: 3), [])
    }

    func testKeepingOneRejectsOnlyUnmarkedShotsInOneUndo() {
        let lib = library([10, 10, 11, 11, 50])
        lib.photos[1].rating = 3
        lib.setSelection([2], cursor: 2)
        XCTAssertEqual(lib.rejectable(keeping: 2), [0, 3])
        lib.keepFromBurst(2)
        XCTAssertEqual(lib.photos.map(\.rejected), [true, false, false, true, false])
        XCTAssertEqual(lib.cursorID, 2, "stays, to be given a color")
        lib.undo()
        XCTAssertFalse(lib.photos.contains(where: \.rejected))
        XCTAssertEqual(lib.photos[1].rating, 3)
        XCTAssertEqual(lib.selection, [2], "the kept shot alone, so the next mark is for it")
        XCTAssertEqual(lib.cursorID, 2)
        lib.redo()
        XCTAssertEqual(lib.photos.filter(\.rejected).count, 2)
        XCTAssertEqual(lib.selection, [2])
    }

    func testUndoingOneMarkGoesBackToThatShotOfTheBurst() {
        let lib = library([10, 10, 11, 11], advance: true)
        lib.setLabel(.green)
        XCTAssertEqual(lib.cursorID, 1)
        lib.undo()
        XCTAssertEqual(lib.cursorID, 0)
    }

    func testARejectedShotCannotBeTheOneToKeep() {
        let lib = library([10, 10, 10])
        lib.photos[0].rejected = true
        lib.keepFromBurst(0)
        XCTAssertEqual(lib.photos.map(\.rejected), [true, false, false])
    }

    func testAColorThenMovesPastTheRejectedRest() {
        let lib = library([10, 10, 11, 11, 50], advance: true)
        lib.setSelection([1], cursor: 1)
        lib.skipsRejectedBurst = true
        lib.keepFromBurst(1)
        lib.setLabel(.green)
        XCTAssertEqual(lib.cursorID, 4)
        XCTAssertEqual(lib.photos[1].label, .green)
    }

    func testWithoutTheSwitchAMarkMovesToTheNextPhotoAsBefore() {
        let lib = library([10, 10, 11, 11, 50], advance: true)
        lib.keepFromBurst(0)
        lib.setLabel(.green)
        XCTAssertEqual(lib.cursorID, 1)
    }

    func testKeepingFromASelectedBurstLeavesOnlyTheKeptShotSelected() {
        let lib = library([10, 10, 11, 11])
        lib.setSelection([0, 1, 2, 3], cursor: 1)
        lib.keepFromBurst(1)
        lib.setLabel(.green)
        XCTAssertEqual(lib.photos.map(\.label), [nil, .green, nil, nil])
    }

    func testAColorMovesPastTheRejectedRestAlsoWhenAFilterHidesTheKeptShot() {
        for burst in [[10.0, 10, 11, 11, 50], [10, 10, 10, 50]] {
            let lib = library(burst, advance: true)
            lib.skipsRejectedBurst = true
            lib.toggleUnlabeledOnly()
            lib.setSelection([1], cursor: 1)
            lib.keepFromBurst(1)
            lib.setLabel(.green)
            XCTAssertEqual(lib.cursorID, burst.count - 1)
        }
    }

    func testUndoingAKeepWhileTheKeptShotIsHiddenSelectsOneShot() {
        let lib = library([10, 10, 11, 11])
        lib.setSelection([1], cursor: 1)
        lib.setLabel(.green)
        lib.setSelection([1], cursor: 1)
        lib.keepFromBurst(1)
        lib.toggleUnlabeledOnly()
        lib.undo()
        XCTAssertEqual(lib.selection.count, 1)
        XCTAssertFalse(lib.photos.contains(where: \.rejected))
    }
}
