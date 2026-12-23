import XCTest
@testable import Winnow

/// Photos backed by real files, so deletion and copying can be exercised for real (in temp dirs only).
class RealFilesTestCase: TempDirTestCase {
    @discardableResult
    func realPhoto(_ id: Int, jpeg: Bool = false, sidecar: Bool = false, label: ColorLabel? = nil, rating: Int = 0,
                   in folder: URL? = nil) throws -> Photo {
        let name = String(format: "IMG_%04d.ARW", id)
        let url = try touch(name, bytes: 1000 + id, in: folder)
        var p = Photo(id: id, url: url, name: name, stem: String(name.dropLast(4)), fileSize: Int64(1000 + id),
                      modified: Date(timeIntervalSince1970: 1_000_000 + Double(id)), isRAW: true)
        if jpeg { p.companions = [try touch(String(format: "IMG_%04d.JPG", id), bytes: 50, in: folder)] }
        if sidecar {
            let xmp = XMPSidecar.url(for: url)
            try XMPSidecar.write(to: xmp, label: .red, rating: 0, rejected: false)
            p.sidecar = xmp
        }
        p.label = label; p.rating = rating
        return p
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
}

final class CardCleanerTests: RealFilesTestCase {

    func testFilesForPhotoIncludesJpegAndSidecar() throws {
        let p = try realPhoto(1, jpeg: true, sidecar: true)
        XCTAssertEqual(Set(CardCleaner.files(for: p).map(\.lastPathComponent)), ["IMG_0001.ARW", "IMG_0001.JPG", "IMG_0001.xmp"])
    }

    func testPlanTotalsSizeAndCountsMarkedPhotos() throws {
        let a = try realPhoto(1, label: .red), b = try realPhoto(2, rating: 3), c = try realPhoto(3)
        let plan = CardCleaner.plan([a, b, c])
        XCTAssertEqual(plan.count, 3)
        XCTAssertEqual(plan.marked, 2)
        XCTAssertEqual(plan.bytes, 1001 + 1002 + 1003)
    }

    func testLeftoversNeverIncludeExportedLabeledOrRatedPhotos() throws {
        let kept = try realPhoto(1, label: .red)
        let labeledNotCopied = try realPhoto(2, label: .blue)
        let ratedNotCopied = try realPhoto(3, rating: 2)
        let plain = try realPhoto(4)
        let rejected = try realPhoto(5)
        var rej = rejected; rej.rejected = true

        let leftovers = CardCleaner.leftovers(in: [kept, labeledNotCopied, ratedNotCopied, plain, rej], excluding: [kept])
        XCTAssertEqual(leftovers.map(\.id), [4, 5], "only plain and rejected photos are fair game")
    }

    func testPermanentDeleteRemovesRawJpegAndSidecar() throws {
        let p = try realPhoto(1, jpeg: true, sidecar: true), keep = try realPhoto(2, jpeg: true, sidecar: true)
        let outcome = CardCleaner.delete([p], mode: .permanent)
        XCTAssertEqual(outcome.deleted, [1])
        XCTAssertTrue(outcome.failures.isEmpty)
        for url in CardCleaner.files(for: keep) { XCTAssertTrue(exists(url), "other photos are untouched") }
        XCTAssertFalse(exists(p.url)); XCTAssertFalse(exists(p.companions[0])); XCTAssertFalse(exists(XMPSidecar.url(for: p.url)))
    }

    func testFailedRawDeleteKeepsItsSidecarAndJpeg() throws {
        let p = try realPhoto(1, jpeg: true, sidecar: true)
        struct Boom: Error {}
        let outcome = CardCleaner.delete([p], mode: .permanent) { url, mode in
            if url.pathExtension == "ARW" { throw Boom() }
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertTrue(outcome.deleted.isEmpty)
        XCTAssertEqual(outcome.failures.count, 1)
        XCTAssertTrue(exists(p.url) && exists(p.companions[0]) && exists(XMPSidecar.url(for: p.url)),
                      "a photo that couldn't be deleted must keep its labels and JPEG")
    }

    func testTrashModeAsksTheRemoverForTrashNotPermanent() throws {
        let p = try realPhoto(1, jpeg: true)
        var modes: [CardCleaner.Mode] = []
        let outcome = CardCleaner.delete([p], mode: .trash) { _, mode in modes.append(mode) }   // pretend-trash: nothing touched
        XCTAssertEqual(outcome.deleted, [1])
        XCTAssertEqual(modes.count, 2)
        XCTAssertTrue(modes.allSatisfy { $0 == .trash })
    }

    func testOneFailureDoesNotStopTheRest() throws {
        let a = try realPhoto(1), b = try realPhoto(2), c = try realPhoto(3)
        struct Boom: Error {}
        let outcome = CardCleaner.delete([a, b, c], mode: .permanent) { url, _ in
            if url.lastPathComponent == "IMG_0002.ARW" { throw Boom() }
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertEqual(outcome.deleted, [1, 3])
        XCTAssertTrue(exists(b.url))
    }
}

final class LibraryDeleteAndCopyTests: RealFilesTestCase {

    private func library(_ photos: [Photo]) -> Library {
        Pref.register()
        UserDefaults.standard.set(false, forKey: "writeSidecars")
        let lib = newLibrary()
        lib.photos = photos
        lib.folderURL = dir
        lib.recount()
        lib.rebuildVisible(preserveCursor: false)
        lib.setSelection([0], cursor: 0)
        return lib
    }

    func testTogglingSubfoldersRereadsTheOpenFolderAtOnce() throws {
        Pref.register()
        UserDefaults.standard.set(false, forKey: "includeSubfolders")
        defer { UserDefaults.standard.set(false, forKey: "includeSubfolders") }
        try touch("IMG_0000.ARW")
        try touch("IMG_0001.ARW", in: dir.appendingPathComponent("day2", isDirectory: true))
        try touch("IMG_0002.ARW", in: dir.appendingPathComponent("day2", isDirectory: true))

        let lib = newLibrary()
        lib.open(dir, deepFallback: false)
        waitUntil { !lib.isScanning && lib.hasPhotos }
        XCTAssertEqual(lib.photos.count, 1, "only the photo sitting directly in the folder")

        lib.toggleSubfolders()
        XCTAssertTrue(Pref.includeSubfolders)
        waitUntil { !lib.isScanning && lib.photos.count == 3 }
        XCTAssertEqual(lib.photos.count, 3, "the grid changes right away, without reopening the folder")
        XCTAssertEqual(lib.toast, "Showing photos in subfolders too")

        lib.toggleSubfolders()
        XCTAssertFalse(Pref.includeSubfolders)
        waitUntil { !lib.isScanning && lib.photos.count == 1 }
        XCTAssertEqual(lib.photos.count, 1)
        XCTAssertEqual(lib.toast, "Showing only this folder’s photos")
    }

    func testDeletingAllRejectedRemovesOnlyTheRejectsEvenWhenHidden() throws {
        let photos = try (0..<5).map { try realPhoto($0, jpeg: $0 == 3) }
        let lib = library(photos)
        lib.click(id: 1, shift: false, command: false); lib.toggleReject()
        lib.click(id: 3, shift: false, command: false); lib.toggleReject()
        var f = lib.filter; f.hideRejected = true; lib.setFilter(f)             // rejects hidden from the grid
        XCTAssertEqual(lib.visibleCount, 3)

        let rejects = lib.rejectedPhotos
        XCTAssertEqual(rejects.map(\.name), ["IMG_0001.ARW", "IMG_0003.ARW"], "hidden rejects are included, in name order")

        var done = false
        lib.delete(rejects, mode: .permanent) { _ in done = true }
        waitUntil { done }

        XCTAssertEqual(lib.photos.map(\.name), ["IMG_0000.ARW", "IMG_0002.ARW", "IMG_0004.ARW"])
        XCTAssertEqual(lib.rejectedCount, 0)
        XCTAssertTrue(lib.rejectedPhotos.isEmpty)
        XCTAssertFalse(exists(dir.appendingPathComponent("IMG_0003.JPG")), "the paired JPEG goes with its RAW")
        XCTAssertTrue(exists(dir.appendingPathComponent("IMG_0002.ARW")), "keepers are untouched")
    }

    func testSelectAllSelectsTheWholeFolderNotJustTheScreen() throws {
        let lib = library((0..<500).map { photo($0) })
        lib.selectAll()
        XCTAssertEqual(lib.selection.count, 500)
        XCTAssertEqual(lib.selectionCount, 500)
        XCTAssertEqual(lib.targetIDs.count, 500, "a label command must reach every selected photo")
        lib.setLabel(.red)
        XCTAssertEqual(lib.labeledCount, 500)
    }

    func testSelectAllUnderAFilterSelectsEverythingShown() throws {
        let lib = library((0..<20).map { photo($0, label: $0 % 4 == 0 ? .green : nil) })
        lib.toggleUnlabeledOnly()
        XCTAssertEqual(lib.visibleCount, 15)
        lib.selectAll()
        XCTAssertEqual(lib.selection.count, 15)
        XCTAssertTrue(lib.selection.allSatisfy { lib.photos[$0].label == nil })
    }

    func testUnlabeledFilterShowsTheRestAndExcludesLabeled() throws {
        let lib = library((0..<10).map { photo($0, label: $0 < 3 ? .red : nil) })
        XCTAssertEqual(lib.unlabeledCount, 7)
        lib.toggleUnlabeledOnly()
        XCTAssertEqual(lib.visibleCount, 7)
        XCTAssertTrue(lib.visible.allSatisfy { lib.photos[$0].label == nil })
        lib.toggleLabeledOnly()                       // switching filters replaces, not stacks
        XCTAssertEqual(lib.visibleCount, 3)
        XCTAssertFalse(lib.filter.onlyUnlabeled)
    }

    func testAutoAdvanceCanBeToggledOff() throws {
        let lib = library((0..<5).map { photo($0) })
        UserDefaults.standard.set(true, forKey: "advanceAfterLabel")
        lib.setLabel(.red); XCTAssertEqual(lib.cursorID, 1)
        lib.toggleAdvance()
        XCTAssertFalse(Pref.advanceAfterLabel)
        lib.setLabel(.red); XCTAssertEqual(lib.cursorID, 1, "stays put when auto-advance is off")
        lib.toggleAdvance()
        XCTAssertTrue(Pref.advanceAfterLabel)
    }

    func testDeletingRepacksIdsAndKeepsKeepers() throws {
        let photos = try (0..<6).map { try realPhoto($0, label: $0 < 2 ? .red : nil) }
        let lib = library(photos)
        lib.toggleUnlabeledOnly()
        lib.selectAll()
        var done = false
        lib.delete(lib.photosForDeletion, mode: .permanent) { _ in done = true }
        waitUntil { done }

        XCTAssertEqual(lib.photos.map(\.name), ["IMG_0000.ARW", "IMG_0001.ARW"])
        XCTAssertEqual(lib.photos.map(\.id), [0, 1], "ids stay equal to array indices")
        XCTAssertFalse(lib.filter.isActive, "the emptied Unlabeled filter is cleared so the keepers show")
        XCTAssertEqual(lib.visibleCount, 2)
        XCTAssertEqual(lib.totalCount, 2)
        XCTAssertTrue(exists(photos[0].url) && exists(photos[1].url))
        XCTAssertFalse(exists(photos[5].url))
        XCTAssertNotNil(lib.cursorID)
    }

    /// A delete on a slow card finishes after another folder was opened. Its result must not remove photos from
    /// the new folder, whose ids are the same numbers.
    func testADeleteFinishingAfterAnotherFolderOpenedLeavesThatFolderAlone() throws {
        let photos = try (0..<4).map { try realPhoto($0) }
        let lib = library(photos)
        var done = false
        lib.delete([photos[1]], mode: .permanent) { _ in done = true }
        let other = (0..<4).map { photo($0, "OTHER_\($0).ARW") }        // opened before the delete finished
        lib.photos = other
        lib.rebuildVisible(preserveCursor: false)
        waitUntil { done }
        XCTAssertEqual(lib.photos.map(\.name), other.map(\.name))
        XCTAssertFalse(exists(photos[1].url), "the file itself was deleted")
    }

    /// Two deletes running at once: the first one's result renumbers the photos, so the second must not remove
    /// whatever now sits at its old number.
    func testTwoDeletesAtOnceRemoveExactlyTheirOwnPhotos() throws {
        let photos = try (0..<5).map { try realPhoto($0) }
        let lib = library(photos)
        var finished = 0
        lib.delete([photos[1]], mode: .permanent) { _ in finished += 1 }
        lib.delete([photos[3]], mode: .permanent) { _ in finished += 1 }
        waitUntil { finished == 2 }
        XCTAssertEqual(lib.photos.map(\.name), ["IMG_0000.ARW", "IMG_0002.ARW", "IMG_0004.ARW"])
        XCTAssertEqual(lib.photos.map(\.id), [0, 1, 2])
    }

    func testDeletingTheCursorPhotoMovesToANeighbor() throws {
        let photos = try (0..<4).map { try realPhoto($0) }
        let lib = library(photos)
        lib.click(id: 1, shift: false, command: false)
        var done = false
        lib.delete([photos[1]], mode: .permanent) { _ in done = true }
        waitUntil { done }
        XCTAssertEqual(lib.photos.count, 3)
        XCTAssertEqual(lib.currentPhoto?.name, "IMG_0002.ARW")
    }

    func testCopyPhotosToAFolderCopiesAndRefusesTheSourceFolder() throws {
        let src = dir.appendingPathComponent("src")
        let a = try realPhoto(1, sidecar: true, in: src), b = try realPhoto(2, in: src)
        let lib = library([a, b]); lib.photos[0].id = 0; lib.photos[1].id = 1
        lib.folderURL = src
        let dest = dir.appendingPathComponent("selects", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        lib.copyPhotos(ids: [0, 1], to: src)
        XCTAssertNil(lib.copyJob, "dropping on the folder you're already in does nothing")

        lib.copyPhotos(ids: [0, 1], to: dest)
        waitUntil { lib.copyJob == nil }
        XCTAssertTrue(exists(dest.appendingPathComponent("IMG_0001.ARW")))
        XCTAssertTrue(exists(dest.appendingPathComponent("IMG_0002.ARW")))
        XCTAssertTrue(exists(dest.appendingPathComponent("IMG_0001.xmp")), "sidecar comes along")
        XCTAssertTrue(exists(a.url) && exists(b.url), "originals stay put")
    }
}

final class BackToTopTests: RealFilesTestCase {

    @MainActor
    func testScrollingMoreThanAScreenOffersBackToTopAndItScrollsHome() throws {
        let lib = Library.shared
        lib.photos = (0..<400).map { photo($0) }
        lib.recount()
        lib.rebuildVisible(preserveCursor: false)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        scroll.hasVerticalScroller = true
        let grid = GridView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        scroll.documentView = grid
        window.contentView?.addSubview(scroll)
        lib.grid = grid
        defer {
            lib.grid = nil
            lib.photos = []; lib.recount(); lib.rebuildVisible(preserveCursor: false)
            lib.gridScrolledDown = false
        }

        grid.libraryReloaded()
        let clip = scroll.contentView
        XCTAssertGreaterThan(grid.frame.height, 3 * clip.bounds.height, "400 photos make a long grid")
        XCTAssertFalse(lib.gridScrolledDown)

        func scrollTo(y: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        scrollTo(y: clip.bounds.height * 0.5)
        XCTAssertFalse(lib.gridScrolledDown, "half a screen down is not far enough")
        scrollTo(y: clip.bounds.height * 2)
        XCTAssertTrue(lib.gridScrolledDown, "more than a screen down offers the button")

        lib.scrollGridToTop()
        waitUntil { clip.bounds.origin.y == 0 }
        XCTAssertEqual(clip.bounds.origin.y, 0, accuracy: 0.5, "the button scrolls the grid back to the first row")
        XCTAssertFalse(lib.gridScrolledDown, "and the button goes away again")
    }
}

final class FolderBrowserTests: RealFilesTestCase {

    // MARK: spring-loaded folders

    @MainActor
    func testARestingDragOpensAClosedFolderButALeavingDragDoesNot() throws {
        let node = FolderNode(url: dir)
        let spring = SpringLoader(delay: 0.05)

        spring.arm(node)
        XCTAssertFalse(node.isExpanded, "not before the drag has rested")
        waitUntil { node.isExpanded }
        XCTAssertTrue(node.isExpanded, "it opens once the drag has rested on it")

        let other = FolderNode(url: dir)
        spring.arm(other)
        spring.cancel()                                   // the drag moved on (or dropped)
        let later = expectation(description: "past the delay")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { later.fulfill() }
        wait(for: [later], timeout: 3)
        XCTAssertFalse(other.isExpanded)
    }

    @MainActor
    func testAFolderKnownToBeEmptyDoesNotSpringOpen() {
        let empty = FolderNode(url: dir)
        empty.children = []                               // read once and found to hold no subfolders
        let spring = SpringLoader(delay: 0.02)
        spring.arm(empty)
        let later = expectation(description: "past the delay")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { later.fulfill() }
        wait(for: [later], timeout: 3)
        XCTAssertFalse(empty.isExpanded)
    }

    func testSubfoldersAreSortedLikeFinderAndSkipHiddenAndPackages() throws {
        for name in ["b", "a10", "a2", ".hidden", "Thing.app"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try touch("file.txt")
        let names = FolderBrowser.subfolders(of: dir).map(\.lastPathComponent)
        XCTAssertEqual(names, ["a2", "a10", "b"])
    }

    func testCreateFolderSanitizesNames() throws {
        let url = try FolderBrowser.createFolder(named: "  2026/Selects  ", in: dir)
        XCTAssertEqual(url.lastPathComponent, "2026-Selects")
        XCTAssertTrue(exists(url))
        XCTAssertThrowsError(try FolderBrowser.createFolder(named: "   ", in: dir))
        XCTAssertThrowsError(try FolderBrowser.createFolder(named: "..", in: dir))
    }

    func testVolumeRootDetection() {
        XCTAssertTrue(FolderBrowser.isVolumeRoot(URL(fileURLWithPath: "/Volumes/Untitled")))
        XCTAssertTrue(FolderBrowser.isVolumeRoot(URL(fileURLWithPath: "/")))
        XCTAssertFalse(FolderBrowser.isVolumeRoot(URL(fileURLWithPath: "/Volumes/Untitled/DCIM")))
        XCTAssertFalse(FolderBrowser.isVolumeRoot(URL(fileURLWithPath: NSHomeDirectory())))
    }

    func testRevealExpandsDownToTheOpenFolder() throws {
        let deep = dir.appendingPathComponent("2026/Iceland/Day1", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        let model = SidebarModel()
        model.favorites = [FolderNode(url: dir, title: "Root")]
        model.reveal(deep)

        let root = model.favorites[0]
        XCTAssertTrue(root.isExpanded)
        let year = try XCTUnwrap(root.children?.first)
        XCTAssertEqual(year.title, "2026"); XCTAssertTrue(year.isExpanded)
        let trip = try XCTUnwrap(year.children?.first)
        XCTAssertEqual(trip.title, "Iceland"); XCTAssertTrue(trip.isExpanded)
        XCTAssertEqual(trip.children?.first?.title, "Day1")
    }

    func testExportJobCallsOnFinish() throws {
        let p = try realPhoto(1)
        let job = ExportJob()
        var finished = false
        job.onFinish = { finished = true }
        job.start(photos: [p], to: dir.appendingPathComponent("out"), options: .init())
        waitUntil { finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(job.copied, 1)
    }
}
