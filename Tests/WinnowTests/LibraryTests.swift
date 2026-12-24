import XCTest
@testable import Winnow

final class LibraryTests: TempDirTestCase {

    private func makeLibrary(count: Int = 10, advance: Bool = false, sidecars: Bool = false) -> Library {
        Pref.register()
        UserDefaults.standard.set(advance, forKey: "advanceAfterLabel")
        UserDefaults.standard.set(sidecars, forKey: "writeSidecars")
        let lib = newLibrary()
        lib.photos = (0..<count).map { photo($0) }
        lib.rebuildVisible(preserveCursor: false)
        lib.setSelection([0], cursor: 0)
        return lib
    }

    // MARK: navigation

    func testArrowNavigationClampsAtTheEnds() {
        let lib = makeLibrary(count: 3)
        lib.moveCursor(by: -1); XCTAssertEqual(lib.cursorID, 0)
        lib.moveCursor(by: 1); lib.moveCursor(by: 1); lib.moveCursor(by: 1)
        XCTAssertEqual(lib.cursorID, 2)
    }

    func testShiftExtendsAndShrinksSelection() {
        let lib = makeLibrary()
        lib.moveCursor(by: 1, extend: true); lib.moveCursor(by: 1, extend: true)
        XCTAssertEqual(lib.selection, [0, 1, 2])
        lib.moveCursor(by: -1, extend: true)
        XCTAssertEqual(lib.selection, [0, 1])
    }

    func testRowNavigationUsesColumnCount() {
        let lib = makeLibrary(count: 10)
        lib.columns = 4
        lib.moveRow(1); XCTAssertEqual(lib.cursorID, 4)
        lib.moveRow(1); XCTAssertEqual(lib.cursorID, 8)
        lib.moveRow(1); XCTAssertEqual(lib.cursorID, 8, "last row — stays put")
        lib.moveRow(-1); XCTAssertEqual(lib.cursorID, 4)
        lib.moveRow(-1); lib.moveRow(-1); XCTAssertEqual(lib.cursorID, 0, "first row — stays put")
    }

    func testShiftClickSelectsRangeAndCommandClickToggles() {
        let lib = makeLibrary()
        lib.click(id: 2, shift: false, command: false)
        lib.click(id: 5, shift: true, command: false)
        XCTAssertEqual(lib.selection, [2, 3, 4, 5])
        lib.click(id: 9, shift: false, command: true)
        XCTAssertTrue(lib.selection.contains(9))
        lib.click(id: 3, shift: false, command: true)
        XCTAssertFalse(lib.selection.contains(3))
    }

    // MARK: labeling

    func testClosingAFolderForgetsUndo() {
        let lib = makeLibrary(count: 2)
        lib.setLabel(.red); lib.setLabel(.blue); lib.undo()
        lib.closeFolder()
        XCTAssertFalse(lib.canUndo); XCTAssertFalse(lib.canRedo)
        lib.undo(); lib.redo()          // used to crash: the photos those steps name are gone
        XCTAssertTrue(lib.photos.isEmpty)
    }

    func testPressingTheSameLabelTwiceClearsIt() {
        let lib = makeLibrary()
        lib.setLabel(.red); XCTAssertEqual(lib.photos[0].label, .red)
        lib.setLabel(.red); XCTAssertNil(lib.photos[0].label)
        lib.setLabel(.red); lib.setLabel(.blue)
        XCTAssertEqual(lib.photos[0].label, .blue, "a different color replaces it")
    }

    func testLabelsApplyToWholeSelection() {
        let lib = makeLibrary()
        lib.click(id: 1, shift: false, command: false)
        lib.click(id: 3, shift: true, command: false)
        lib.setLabel(.green)
        XCTAssertEqual([1, 2, 3].map { lib.photos[$0].label }, [.green, .green, .green])
        XCTAssertNil(lib.photos[0].label)
        XCTAssertEqual(lib.labeledCount, 3)
        XCTAssertEqual(lib.labelCounts[.green], 3)
    }

    func testAdvanceMovesToNextPhotoOnlyForSinglePhotoLabels() {
        let lib = makeLibrary(advance: true)
        lib.setLabel(.red)
        XCTAssertEqual(lib.cursorID, 1)
        lib.click(id: 3, shift: false, command: false)
        lib.click(id: 5, shift: true, command: false)
        lib.setLabel(.blue)
        XCTAssertEqual(lib.cursorID, 5, "multi-selection labeling must not advance")
    }

    func testAdvanceStopsAtTheLastPhoto() {
        let lib = makeLibrary(count: 2, advance: true)
        lib.setLabel(.red); lib.setLabel(.red)
        XCTAssertEqual(lib.cursorID, 1)
    }

    func testRatingAndRejectInteract() {
        let lib = makeLibrary()
        lib.setRating(4); XCTAssertEqual(lib.photos[0].rating, 4)
        lib.setRating(4); XCTAssertEqual(lib.photos[0].rating, 0, "same rating toggles off")
        lib.setRating(3); lib.toggleReject()
        XCTAssertTrue(lib.photos[0].rejected)
        lib.setRating(5)
        XCTAssertFalse(lib.photos[0].rejected, "rating a rejected photo un-rejects it")
    }

    func testAColorTakesARejectBack() {
        let lib = makeLibrary()
        lib.setLabel(.green); lib.toggleReject()
        lib.setLabel(.green)
        XCTAssertFalse(lib.photos[0].rejected)
        XCTAssertEqual(lib.photos[0].label, .green, "the same color again takes the reject back, not the color")
        lib.toggleReject(); lib.setLabel(nil, toggle: false)
        XCTAssertTrue(lib.photos[0].rejected, "clearing a color is no reason to keep a photo")
        lib.undo(); lib.undo(); lib.undo()
        XCTAssertTrue(lib.photos[0].rejected, "undo brings the reject back")
    }

    func testRejectedOnly() {
        let lib = makeLibrary()
        for id in [1, 4] { lib.click(id: id, shift: false, command: false); lib.toggleReject() }
        lib.toggleRejectedOnly()
        XCTAssertEqual(lib.visible, [1, 4])
        lib.toggleHideRejected()
        XCTAssertFalse(lib.visible.contains(1), "hiding them replaces showing only them")
        lib.toggleRejectedOnly()
        lib.setSelection([1], cursor: 1); lib.setLabel(.red)
        XCTAssertEqual(lib.visible, [4], "a color takes it out of the list")
        lib.setSelection([4], cursor: 4); lib.toggleReject()
        XCTAssertFalse(lib.filter.isActive, "nothing rejected any more: all photos again")
        XCTAssertEqual(lib.cursorID, 4)
    }

    // MARK: undo

    func testUndoAndRedoRestoreExactPreviousState() {
        let lib = makeLibrary()
        lib.setLabel(.red); lib.setLabel(.blue); lib.setRating(2)
        lib.undo(); XCTAssertEqual(lib.photos[0].rating, 0)
        lib.undo(); XCTAssertEqual(lib.photos[0].label, .red)
        lib.undo(); XCTAssertNil(lib.photos[0].label)
        XCTAssertFalse(lib.canUndo)
        lib.redo(); XCTAssertEqual(lib.photos[0].label, .red)
        XCTAssertTrue(lib.canRedo)
        lib.setLabel(.green)
        XCTAssertFalse(lib.canRedo, "a new action clears redo")
    }

    // MARK: filtering

    func testLabeledOnlyFilterAndCounts() {
        let lib = makeLibrary()
        lib.click(id: 2, shift: false, command: false); lib.setLabel(.red)
        lib.click(id: 6, shift: false, command: false); lib.setLabel(.blue)
        lib.toggleLabeledOnly()
        XCTAssertEqual(lib.visibleCount, 2)
        XCTAssertEqual(lib.totalCount, 10)
        lib.clearFilters()
        XCTAssertEqual(lib.visibleCount, 10)
    }

    func testColorFilterIsAnyOfSelectedColors() {
        let lib = makeLibrary()
        for (id, label) in [(0, ColorLabel.red), (1, .blue), (2, .red), (3, .green)] {
            lib.click(id: id, shift: false, command: false); lib.setLabel(label)
        }
        lib.toggleColorFilter(.red); XCTAssertEqual(lib.visibleCount, 2)
        lib.toggleColorFilter(.blue); XCTAssertEqual(lib.visibleCount, 3)
        lib.toggleColorFilter(.red); XCTAssertEqual(lib.visibleCount, 1)
    }

    func testRelabelingUnderAFilterKeepsCursorOnTheNextPhoto() {
        let lib = makeLibrary(advance: true)
        for id in [0, 1, 2] { lib.click(id: id, shift: false, command: false); lib.setLabel(.red) }
        lib.toggleColorFilter(.red)
        XCTAssertEqual(lib.visible, [0, 1, 2])
        lib.click(id: 1, shift: false, command: false)
        lib.setLabel(.blue)            // photo 1 leaves the red filter
        XCTAssertEqual(lib.visible, [0, 2])
        XCTAssertEqual(lib.cursorID, 2, "cursor lands on the photo that took its place — nothing skipped")
    }

    /// The next photo slides into the place of the one that left, so it must be the one shown, not the one after.
    func testAMarkThatHidesThePhotoNeverSkipsTheNextOne() {
        func check(_ name: String, _ hide: (inout PhotoFilter) -> Void, _ mark: (Library) -> Void) {
            let lib = makeLibrary(advance: true)
            lib.photos = (0..<10).map { photo($0, rating: 4) }
            var f = lib.filter; hide(&f); lib.setFilter(f)
            lib.click(id: 4, shift: false, command: false)
            mark(lib)
            XCTAssertFalse(lib.visible.contains(4), name)
            XCTAssertEqual(lib.cursorID, 5, name)
            lib.click(id: 9, shift: false, command: false)
            mark(lib)
            XCTAssertEqual(lib.cursorID, 8, "\(name): the last one left, so the one before it")
        }
        check("label", { $0.onlyUnlabeled = true }) { $0.setLabel(.red) }
        check("stars", { $0.minRating = 2 }) { $0.setRating(1) }
        check("reject", { $0.hideRejected = true }) { $0.toggleReject() }
    }

    func testHideRejected() {
        let lib = makeLibrary()
        lib.click(id: 4, shift: false, command: false); lib.toggleReject()
        var f = lib.filter; f.hideRejected = true; lib.setFilter(f)
        XCTAssertEqual(lib.visibleCount, 9)
        XCTAssertFalse(lib.visible.contains(4))
    }

    func testSortByCaptureTimeKeepsEveryPhoto() {
        let lib = makeLibrary(count: 4)
        let base = Date(timeIntervalSince1970: 5_000)
        lib.photos[0].captured = base.addingTimeInterval(30)
        lib.photos[1].captured = base.addingTimeInterval(10)
        lib.photos[2].captured = base.addingTimeInterval(20)
        lib.photos[3].captured = base
        lib.setSort(.captureTime)
        XCTAssertEqual(lib.visible, [3, 1, 2, 0])
    }

    // MARK: folder removed behind our back

    func testAFolderDeletedOutsideWinnowIsClosedWithANotice() throws {
        let lib = makeLibrary(count: 3)
        let shoot = dir.appendingPathComponent("shoot", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        lib.folderURL = shoot
        XCTAssertFalse(lib.closeFolderIfGone(), "still there: nothing happens")
        XCTAssertEqual(lib.photos.count, 3)

        try FileManager.default.removeItem(at: shoot)
        XCTAssertTrue(lib.closeFolderIfGone())
        XCTAssertFalse(lib.hasFolder)
        XCTAssertTrue(lib.photos.isEmpty)
        XCTAssertEqual(lib.toast?.contains("shoot"), true)
        XCTAssertFalse(lib.closeFolderIfGone(), "nothing open any more")
    }

    // MARK: card pulled and put back

    func testPullingTheCardClosesItsFolderAndRemembersWhereYouWere() throws {
        let lib = makeLibrary(count: 3)
        let card = dir.appendingPathComponent("CARD", isDirectory: true)
        let shoot = card.appendingPathComponent("DCIM/100MSDCF", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        lib.folderURL = shoot
        lib.setSelection([2], cursor: 2)

        lib.volumeDidUnmount(dir.appendingPathComponent("CARD2"))          // another card: nothing happens
        XCTAssertTrue(lib.hasFolder)

        lib.volumeDidUnmount(card)
        XCTAssertFalse(lib.hasFolder)
        XCTAssertTrue(lib.photos.isEmpty)
        XCTAssertEqual(lib.pulledFolder, shoot)
        XCTAssertEqual(lib.pulledCursorName, "IMG_0002.ARW")
        XCTAssertEqual(lib.toast?.contains("CARD"), true)
        XCTAssertEqual(lib.toast?.contains("labels are saved"), true)
    }

    /// Puts a real file for the library's photo 0 inside `folder`, so the card can be recognised by it.
    private func placePhoto(_ lib: Library, in folder: URL) throws {
        let url = folder.appendingPathComponent("IMG_0000.ARW")
        try Data(count: 100).write(to: url)
        let modified = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        lib.photos[0] = Photo(id: 0, url: url, name: "IMG_0000.ARW", stem: "IMG_0000", fileSize: 100, modified: modified, isRAW: true)
    }

    private func mount(_ lib: Library, _ volume: URL) {
        let done = expectation(description: "mount handled")
        lib.volumeDidMount(volume) { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    func testTheSameCardComingBackReopensItsFolder() throws {
        let lib = makeLibrary(count: 1)
        let card = dir.appendingPathComponent("CARD", isDirectory: true)
        let shoot = card.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        try placePhoto(lib, in: shoot)
        lib.folderURL = shoot
        lib.volumeDidUnmount(card)

        mount(lib, dir.appendingPathComponent("OTHER"))                    // a different card: stays closed
        XCTAssertFalse(lib.hasFolder)
        mount(lib, card)
        XCTAssertEqual(lib.folderURL, shoot)
        XCTAssertNil(lib.pulledFolder)
    }

    /// Another card with the same name and the same file names, but different photos, mounts where the pulled one
    /// was. It must not be opened as if it were the first card.
    func testADifferentCardWithTheSameNameIsNotReopened() throws {
        let lib = makeLibrary(count: 1)
        let card = dir.appendingPathComponent("Untitled", isDirectory: true)
        let shoot = card.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        try placePhoto(lib, in: shoot)
        lib.folderURL = shoot
        lib.volumeDidUnmount(card)

        let photo = shoot.appendingPathComponent("IMG_0000.ARW")           // card B: same name, another shot
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: photo.path)
        mount(lib, card)
        XCTAssertFalse(lib.hasFolder)
        XCTAssertEqual(lib.pulledFolder, shoot, "still waiting for the real card")
    }

    func testIsInsideDoesNotConfuseSimilarNames() {
        XCTAssertTrue(FolderPresence.isInside(URL(fileURLWithPath: "/Volumes/CARD/DCIM"), URL(fileURLWithPath: "/Volumes/CARD")))
        XCTAssertTrue(FolderPresence.isInside(URL(fileURLWithPath: "/Volumes/CARD"), URL(fileURLWithPath: "/Volumes/CARD/")))
        XCTAssertFalse(FolderPresence.isInside(URL(fileURLWithPath: "/Volumes/CARD2/DCIM"), URL(fileURLWithPath: "/Volumes/CARD")))
    }

    /// Label changes made just before the pull couldn't reach the card. They are written when it comes back,
    /// so the card's older sidecar doesn't win over them on reopening.
    func testFailedSidecarWritesAreRetriedWhenTheCardReturns() throws {
        let card = dir.appendingPathComponent("CARD", isDirectory: true)
        let photo = card.appendingPathComponent("DCIM/A.ARW"), sidecar = card.appendingPathComponent("DCIM/A.xmp")
        let stamp = PhotoStamp(path: photo.path, size: 100, modifiedSecond: 1_000_000)
        sidecars.enqueue(sidecar: sidecar, photo: stamp, label: .green, rating: 2, rejected: false)
        sidecars.flush()                                         // folder missing: the write fails
        XCTAssertNil(XMPSidecar.read(sidecar))

        try FileManager.default.createDirectory(at: sidecar.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 100).write(to: photo)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: photo.path)
        XCTAssertEqual(sidecars.retryFailed(under: card), 0)
        XCTAssertEqual(XMPSidecar.read(sidecar)?.label, .green)
        XCTAssertEqual(XMPSidecar.read(sidecar)?.rating, 2)
    }

    /// A different card mounted at the same path holds a photo with the same name. Its sidecar must not get the
    /// first card's labels.
    /// Another card that took the same name gets nothing written, and the job waits for its own card instead of
    /// being thrown away (Winnow would otherwise reopen the first card with its older sidecar labels).
    func testFailedSidecarWritesWaitForTheirOwnCard() throws {
        let writer = SidecarWriter(failedFile: dir.appendingPathComponent("unwritten.json"))
        let card = dir.appendingPathComponent("Untitled", isDirectory: true)
        let photo = card.appendingPathComponent("DCIM/A.ARW"), sidecar = card.appendingPathComponent("DCIM/A.xmp")
        writer.enqueue(sidecar: sidecar, photo: PhotoStamp(path: photo.path, size: 100, modifiedSecond: 1_000_000),
                       label: .red, rating: 5, rejected: false)
        writer.flush()                                                       // card pulled: fails

        try FileManager.default.createDirectory(at: sidecar.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 100).write(to: photo)                                // card B: same name and size, another shot
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3_000_000)], ofItemAtPath: photo.path)
        writer.retryFailed(under: card)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertEqual(writer.failedCount, 1, "kept for card A")

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: photo.path)
        writer.retryFailed(under: card)                                      // card A is back
        XCTAssertEqual(XMPSidecar.read(sidecar)?.label, .red)
        XCTAssertEqual(writer.failedCount, 0)
    }

    /// Labels set in Lightroom on another Mac while the card was out are newer than Winnow's unwritten change.
    func testASidecarEditedElsewhereMeanwhileIsNotOverwritten() throws {
        let writer = SidecarWriter(failedFile: dir.appendingPathComponent("unwritten.json"))
        let card = dir.appendingPathComponent("CARD", isDirectory: true), away = dir.appendingPathComponent("away", isDirectory: true)
        let shoot = card.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        let photo = shoot.appendingPathComponent("A.ARW"), sidecar = shoot.appendingPathComponent("A.xmp")
        try Data(count: 100).write(to: photo)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: photo.path)
        try XMPSidecar.write(to: sidecar, label: .green, rating: 1, rejected: false)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5_000_000)], ofItemAtPath: sidecar.path)

        writer.enqueue(sidecar: sidecar, photo: PhotoStamp(path: photo.path, size: 100, modifiedSecond: 1_000_000),
                       label: .blue, rating: 4, rejected: false)
        _ = writer.failedCount                                               // the change is queued (the card is in)
        try FileManager.default.moveItem(at: card, to: away)                 // pulled before the write
        writer.flush()
        try FileManager.default.moveItem(at: away, to: card)                 // back, after an edit elsewhere:
        try XMPSidecar.write(to: sidecar, label: .purple, rating: 2, rejected: false)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 6_000_000)], ofItemAtPath: sidecar.path)

        writer.retryFailed(under: card)
        XCTAssertEqual(XMPSidecar.read(sidecar)?.label, .purple, "the newer edit wins")
        XCTAssertEqual(writer.failedCount, 0)
    }

    /// Quitting before the card comes back must not lose the label changes that couldn't be written.
    func testUnwrittenSidecarsSurviveAQuitAndAreWrittenWhenTheFolderOpens() throws {
        let store = dir.appendingPathComponent("unwritten.json")
        let card = dir.appendingPathComponent("CARD", isDirectory: true)
        let photo = card.appendingPathComponent("DCIM/A.ARW"), sidecar = card.appendingPathComponent("DCIM/A.xmp")
        let stamp = PhotoStamp(path: photo.path, size: 100, modifiedSecond: 1_000_000)

        let before = SidecarWriter(failedFile: store)
        before.enqueue(sidecar: sidecar, photo: stamp, label: .blue, rating: 4, rejected: false)
        before.flush()                                                       // card gone: fails, saved to disk
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path))

        let afterRelaunch = SidecarWriter(failedFile: store)
        XCTAssertEqual(afterRelaunch.failedCount, 1)
        try FileManager.default.createDirectory(at: sidecar.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 100).write(to: photo)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: photo.path)
        XCTAssertEqual(afterRelaunch.retryFailed(under: card.appendingPathComponent("DCIM")), 0)
        XCTAssertEqual(XMPSidecar.read(sidecar)?.label, .blue)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path), "nothing left to write")
    }

    /// A card that comes back while another holds its name mounts as "Untitled 1". Only that: a backup drive or
    /// folder holding a copy of the card never gets its writes.
    func testAPhotoIsLookedForUnderTheCardsNewNameOnly() {
        let stamp = PhotoStamp(path: "/Volumes/WinnowNoSuchCard/DCIM/100MSDCF/A.ARW", size: 5, modifiedSecond: 7)
        XCTAssertEqual(stamp.onVolume(URL(fileURLWithPath: "/Volumes/WinnowNoSuchCard 1"))?.path,
                       "/Volumes/WinnowNoSuchCard 1/DCIM/100MSDCF/A.ARW")
        XCTAssertEqual(stamp.onVolume(URL(fileURLWithPath: "/Volumes/WinnowNoSuchCard 1"))?.size, 5)
        XCTAssertNil(stamp.onVolume(URL(fileURLWithPath: "/Volumes/Backup")))
        XCTAssertNil(stamp.onVolume(URL(fileURLWithPath: "/Volumes/WinnowNoSuchCard backup")))
        XCTAssertNil(stamp.onVolume(URL(fileURLWithPath: "/Users/me/WinnowNoSuchCard 1")))
        XCTAssertNil(PhotoStamp(path: "/Users/me/A.ARW", size: 5, modifiedSecond: 7).onVolume(URL(fileURLWithPath: "/Volumes/X 1")))
        XCTAssertEqual(PhotoStamp.pathOnVolume("/Volumes/Untitled"), "")
        XCTAssertEqual(PhotoStamp.pathOnVolume("/Volumes/Untitled/DCIM"), "DCIM")
    }

    func testTheBackgroundCheckClosesAGoneFolderButNotOneThatIsStillThere() throws {
        let lib = makeLibrary(count: 2)
        let shoot = dir.appendingPathComponent("shoot", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        lib.folderURL = shoot

        lib.checkOpenFolderStillExists()
        let stays = expectation(description: "give the background check time to (not) act")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { stays.fulfill() }
        wait(for: [stays], timeout: 3)
        XCTAssertTrue(lib.hasFolder, "an existing folder must stay open")

        try FileManager.default.removeItem(at: shoot)
        lib.checkOpenFolderStillExists()
        wait(for: [expectation(for: NSPredicate { _, _ in !lib.hasFolder }, evaluatedWith: nil)], timeout: 3)
        XCTAssertEqual(lib.toast?.contains("shoot"), true)
    }

    // MARK: sort by size, type filter, status text

    /// A photo with a chosen name, size and RAW-ness (the shared `photo(_:)` helper is always a 100-byte ARW).
    private func sized(_ id: Int, _ name: String, _ bytes: Int64, raw: Bool) -> Photo {
        Photo(id: id, url: dir.appendingPathComponent(name), name: name, stem: (name as NSString).deletingPathExtension,
              fileSize: bytes, modified: Date(timeIntervalSince1970: 1_000_000 + Double(id)), isRAW: raw)
    }

    private func library(_ photos: [Photo]) -> Library {
        let lib = makeLibrary(count: 0)
        lib.photos = photos
        lib.recount()
        lib.rebuildVisible(preserveCursor: false)
        lib.setSelection([0], cursor: 0)
        return lib
    }

    func testSortByFileSizePutsTheLargestFirst() {
        let lib = library([sized(0, "a.ARW", 300, raw: true), sized(1, "b.ARW", 900, raw: true),
                           sized(2, "c.JPG", 100, raw: false), sized(3, "d.ARW", 900, raw: true)])
        lib.setSort(.fileSize)
        XCTAssertEqual(lib.visible, [1, 3, 0, 2], "biggest first; photos of equal size keep name order")
        XCTAssertEqual(SortKey.fileSize.rawValue, "File Size")
        XCTAssertTrue(SortKey.allCases.contains(.fileSize), "the toolbar's sort menu lists every case")
    }

    func testFilterByFileTypeAndCountsPerType() {
        let lib = library([sized(0, "a.ARW", 1, raw: true), sized(1, "b.arw", 1, raw: true), sized(2, "c.JPG", 1, raw: false),
                           sized(3, "d.DNG", 1, raw: true), sized(4, "e.jpeg", 1, raw: false), sized(5, "f.png", 1, raw: false)])

        XCTAssertEqual(lib.typeCounts.map(\.type), ["ARW", "DNG", "JPEG", "JPG", "PNG"], "capitals, sorted, extensions merged regardless of case")
        XCTAssertEqual(lib.typeCounts.map(\.count), [2, 1, 1, 1, 1])
        XCTAssertEqual(lib.rawCount, 3)

        var f = lib.filter; f.fileType = "ARW"; lib.setFilter(f)
        XCTAssertEqual(lib.visible, [0, 1])
        XCTAssertTrue(lib.filter.isActive, "a type filter counts as an active filter, so All lights up only when it is cleared")

        f.fileType = PhotoFilter.anyRAW; lib.setFilter(f)
        XCTAssertEqual(lib.visible, [0, 1, 3], "All RAW takes every RAW format")

        lib.clearFilters()
        XCTAssertEqual(lib.visibleCount, 6)
        XCTAssertNil(lib.filter.fileType)
    }

    func testTheStarFilterShowsThatManyAndUp() {
        let lib = library((0..<6).map { i in var p = sized(i, "\(i).ARW", 1, raw: true); p.rating = i; return p })
        var f = lib.filter; f.minRating = 4; lib.setFilter(f)
        XCTAssertEqual(lib.visible, [4, 5])
        XCTAssertTrue(lib.filter.isActive)

        lib.setSelection([4], cursor: 4)
        lib.setRating(1)
        XCTAssertEqual(lib.visible, [5], "a photo rated lower leaves the view")

        lib.clearFilters()
        XCTAssertEqual(lib.visibleCount, 6)
        XCTAssertEqual([0, 3, 5].map(PhotoFilter.starsTitle), ["Any Stars", "★★★ and up", "★★★★★"])
    }

    func testStarredPhotosAreNeverOfferedForDeletionTogether() {
        var f = PhotoFilter()
        XCTAssertFalse(f.offersDeleteShown)
        f.onlyUnlabeled = true
        XCTAssertTrue(f.offersDeleteShown)
        f.minRating = 1
        XCTAssertFalse(f.offersDeleteShown)
    }

    func testTheTypeFilterCombinesWithTheOtherFilters() {
        var rejected = sized(1, "b.ARW", 1, raw: true); rejected.rejected = true
        let lib = library([sized(0, "a.ARW", 1, raw: true), rejected, sized(2, "c.JPG", 1, raw: false)])
        var f = lib.filter; f.fileType = "ARW"; f.hideRejected = true; lib.setFilter(f)
        XCTAssertEqual(lib.visible, [0])
    }

    func testSelectionSummaryShowsTheFileSizeOrTheTotal() {
        func mb(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        let lib = library([sized(0, "a.ARW", 24_600_000, raw: true), sized(1, "b.ARW", 2_500_000, raw: true), sized(2, "c.JPG", 512_000, raw: false)])

        lib.click(id: 0, shift: false, command: false)
        XCTAssertEqual(lib.selectionSummary, "a.ARW  ·  \(mb(24_600_000))")
        XCTAssertTrue(lib.selectionSummary.hasSuffix("24.6 MB"), "the status bar example from the v0.1.0 feedback round")

        lib.click(id: 1, shift: false, command: true)
        XCTAssertEqual(lib.selectionSummary, "2 selected  ·  \(mb(27_100_000))", "several photos show their total")

        lib.closeFolder()
        XCTAssertEqual(lib.selectionSummary, "", "nothing to say with no photo under the cursor")
    }

    // MARK: persistence

    func testDecisionsAreWrittenToSidecarsAndBackToTheLocalStore() throws {
        let lib = makeLibrary(count: 2, sidecars: true)
        lib.setLabel(.purple)
        sidecars.flush()
        let sidecar = XMPSidecar.url(for: lib.photos[0].url)
        XCTAssertEqual(XMPSidecar.read(sidecar)?.label, .purple)
        XCTAssertEqual(marks.state(for: lib.photos[0].fingerprint)?.label, ColorLabel.purple.rawValue)

        lib.setLabel(nil, toggle: false)
        sidecars.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertNil(marks.state(for: lib.photos[0].fingerprint))
    }
}
