import XCTest
@testable import Winnow

final class BurstTests: TempDirTestCase {
    /// One photo per number: the second it was taken, or nil when the file didn't say.
    private func library(_ seconds: [Double?], advance: Bool = false) -> Library {
        Pref.register()
        UserDefaults.standard.set(false, forKey: "writeSidecars")
        UserDefaults.standard.set(advance, forKey: "advanceAfterLabel")
        let lib = newLibrary()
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

    func testRejectingAWholeBurstLeavesMarkedShotsAndMovesOn() {
        let lib = library([10, 10, 11, 11, 50], advance: true)
        lib.photos[1].rating = 3
        lib.setSelection([2], cursor: 2)
        XCTAssertTrue(lib.canRejectBurst)
        lib.rejectBurst(2)
        XCTAssertEqual(lib.photos.map(\.rejected), [true, false, true, true, false])
        XCTAssertEqual(lib.cursorID, 4, "past the burst")
        lib.undo()
        XCTAssertFalse(lib.photos.contains(where: \.rejected))
        XCTAssertEqual(lib.selection, [2], "one step, back where it was")
    }

    func testRejectingAWholeBurstWhileAFilterHidesRejects() {
        let lib = library([10, 10, 10, 50], advance: true)
        lib.toggleUnlabeledOnly()
        lib.toggleHideRejected()
        lib.setSelection([1], cursor: 1)
        lib.rejectBurst(1)
        XCTAssertEqual(lib.visible, [3])
        XCTAssertEqual(lib.selection, [3])
    }

    func testRejectingAWholeBurstNeedsABurst() {
        let lib = library([10, 50, 90])
        XCTAssertFalse(lib.canRejectBurst)
        lib.rejectBurst(0)
        XCTAssertFalse(lib.photos.contains(where: \.rejected))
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
        lib.keepFromBurst(1)
        lib.setLabel(.green)
        XCTAssertEqual(lib.cursorID, 4)
        XCTAssertEqual(lib.photos[1].label, .green)
    }

    func testAMarkMovesToTheNextShotWhenTheRestIsNotRejected() {
        let lib = library([10, 10, 11, 11, 50], advance: true)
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

    // MARK: the bursts still to decide

    /// Photo 0, a burst (1-3), photo 4, a burst (5-8), photo 9.
    private func twoBursts() -> Library {
        let lib = library([0, 10, 10, 11, 20, 30, 30, 31, 31, 50])
        lib.recount()
        lib.toggleOpenBursts()
        return lib
    }

    func testBurstsToDecideShowsOnlyBurstsAndKeepingOneBringsUpTheNext() {
        let lib = twoBursts()
        XCTAssertEqual(lib.openBurstCount, 2)
        XCTAssertEqual(lib.visible, [1, 2, 3, 5, 6, 7, 8])
        XCTAssertFalse(lib.filter.offersDeleteShown)
        lib.setSelection([3], cursor: 3)
        lib.keepFromBurst(3)
        XCTAssertEqual(lib.visible, [5, 6, 7, 8])
        XCTAssertEqual(lib.cursorID, 5, "the first shot of the next burst, not one in its middle")
        XCTAssertEqual(lib.selection, [5])
        lib.undo()
        XCTAssertEqual(lib.cursorID, 3)
        XCTAssertEqual(lib.openBurstCount, 2)
    }

    func testDecidingTheLastBurstGoesBackToAllPhotosOnTheKeptShot() {
        let lib = twoBursts()
        lib.setSelection([1], cursor: 1); lib.keepFromBurst(1)
        lib.setSelection([7], cursor: 7); lib.keepFromBurst(7)
        XCTAssertFalse(lib.filter.isActive)
        XCTAssertEqual(lib.visibleCount, 10)
        XCTAssertEqual(lib.selection, [7])
        XCTAssertEqual(lib.photos.filter(\.rejected).map(\.id), [2, 3, 5, 6, 8])
    }

    func testABurstWithEveryShotMarkedOrOnlyOneLeftIsDecided() {
        let lib = twoBursts()
        lib.toggleOpenBursts()
        lib.setSelection([1, 2, 3], cursor: 1); lib.setLabel(.green)
        XCTAssertEqual(lib.openBurstCount, 1)
        lib.setSelection([5, 6], cursor: 5); lib.toggleReject()
        XCTAssertEqual(lib.openBurstCount, 1, "two shots are left to choose from")
        lib.setSelection([7], cursor: 7); lib.toggleReject()
        XCTAssertEqual(lib.openBurstCount, 0)
    }

    func testTakingARejectBackInTheRejectedFilterGoesToTheNextReject() {
        for command in [{ $0.toggleReject() }, { $0.setLabel(.green) }] as [(Library) -> Void] {
            let lib = library([10, 10, 10, 10, 50], advance: true)
            lib.selectAll(); lib.toggleReject(); lib.toggleRejectedOnly()
            lib.setSelection([1], cursor: 1)
            command(lib)
            XCTAssertEqual(lib.cursorID, 2)
        }
    }

    func testShiftAfterPickingAShotInTheStripStartsFromThatShot() {
        let lib = library([10, 10, 10, 10, 10, 10])
        lib.moveCursor(by: 0)
        lib.setSelection([3], cursor: 3)            // what a tap in the strip does
        lib.moveCursor(by: 1, extend: true)
        XCTAssertEqual(lib.selection, [3, 4])
    }

    func testMarkingSeveralUnderAFilterGoesToTheNextOneNotPastIt() {
        for (from, to) in [(1, 3), (3, 1)] {        // the cursor at either end of the selection
            let lib = library([10, 20, 30, 40, 50, 60, 70, 80], advance: true)
            lib.toggleUnlabeledOnly()
            lib.setSelection([from], cursor: from)
            lib.moveCursor(by: to - from, extend: true)
            lib.setLabel(.red)
            XCTAssertEqual(lib.cursorID, 4)
        }
    }
}
