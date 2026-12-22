import XCTest
@testable import Winnow

/// Cards pulled and put back, driven through `Library` with folders standing in for cards.
final class FolderPresenceTests: CullingTestCase {
    private var card: URL { dir.appendingPathComponent("CARD", isDirectory: true) }
    private var dcim: URL { card.appendingPathComponent("DCIM", isDirectory: true) }
    private var away: URL { dir.appendingPathComponent("away", isDirectory: true) }

    private func pull() throws { try FileManager.default.moveItem(at: card, to: away) }
    private func putBack() throws { try FileManager.default.moveItem(at: away, to: card) }

    private func mount(_ lib: Library, _ volume: URL) {
        let done = expectation(description: "mount handled")
        lib.volumeDidMount(volume) { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    /// The whole promise: a label made just before the pull is kept, survives a quit, is not written to another card
    /// that took the name, and reaches the first card when that one is back.
    func testALabelMadeAsTheCardIsPulledSurvivesAQuitAndReachesOnlyThatCard() throws {
        let photos = try shoot(2, in: dcim), p = photos[1]
        let bytes = try Data(contentsOf: p.url)
        let lib = library(photos, folder: dcim)
        lib.setSelection([1], cursor: 1)
        lib.setLabel(.red); lib.setRating(4)
        _ = sidecars.failedCount                                    // queued while the card is in, not yet written
        try pull()
        lib.volumeDidUnmount(card)
        XCTAssertEqual(sidecars.failedCount, 1)
        XCTAssertEqual(marks.state(for: p.fingerprint)?.rating, 4)
        let saved = try JSONDecoder().decode([String: MarkState].self,
                                             from: Data(contentsOf: unwrittenFile.deletingLastPathComponent().appendingPathComponent("marks.json")))
        XCTAssertEqual(saved[p.fingerprint]?.label, ColorLabel.red.rawValue, "Winnow's own record is on disk at once")

        let relaunched = SidecarWriter(failedFile: unwrittenFile)   // quit and start again
        XCTAssertEqual(relaunched.failedCount, 1)

        let other = try realPhoto(1, in: dcim)                      // another card, same names, another shot
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 9_000_000)], ofItemAtPath: other.url.path)
        relaunched.retryFailed(under: card)
        mount(lib, card)
        XCTAssertFalse(exists(XMPSidecar.url(for: p.url)))
        XCTAssertFalse(lib.hasFolder)
        XCTAssertEqual(relaunched.failedCount, 1)
        XCTAssertEqual(sidecars.failedCount, 1)
        try FileManager.default.removeItem(at: card)

        try putBack()
        XCTAssertEqual(relaunched.retryFailed(under: card), 0)
        XCTAssertEqual(XMPSidecar.read(XMPSidecar.url(for: p.url))?.label, .red)
        XCTAssertEqual(XMPSidecar.read(XMPSidecar.url(for: p.url))?.rating, 4)
        XCTAssertEqual(try Data(contentsOf: p.url), bytes)
        XCTAssertTrue(p.stamp.isPresent)
        mount(lib, card)                                            // leaves the writer with nothing waiting
        XCTAssertEqual(sidecars.failedCount, 0)
    }

    /// Without a quit: the same card returning writes the label first, then opens where you were with it showing.
    func testTheReturningCardIsWrittenBeforeItsFolderIsRead() throws {
        let photos = try shoot(3, in: dcim)
        let sidecarURL = XMPSidecar.url(for: photos[2].url)
        try XMPSidecar.write(to: sidecarURL, label: .green, rating: 1, rejected: false)
        let lib = library(photos, folder: dcim)
        lib.setSelection([2], cursor: 2)
        lib.setLabel(.purple); lib.setRating(5)
        _ = sidecars.failedCount
        try pull()
        lib.volumeDidUnmount(card)
        XCTAssertFalse(lib.hasPhotos)
        XCTAssertEqual(lib.cursorID, nil)

        try putBack()
        mount(lib, card)
        XCTAssertEqual(lib.toast, "“CARD” is back, so its photos are open again.")
        XCTAssertEqual(XMPSidecar.read(sidecarURL)?.label, .purple)
        waitUntil { !lib.isScanning }
        XCTAssertEqual(lib.photos.count, 3)
        XCTAssertEqual(lib.currentPhoto?.name, photos[2].name)
        XCTAssertEqual(lib.currentPhoto?.label, .purple, "the card's older sidecar must not win")
        XCTAssertEqual(lib.currentPhoto?.rating, 5)
        XCTAssertNil(lib.pulledFolder)
    }

    /// Opening a folder by hand writes what is waiting for it, too.
    func testOpeningAFolderWritesWhatWasWaitingForItFirst() throws {
        let photos = try shoot(1, in: dcim)
        let lib = library(photos, folder: dcim)
        lib.setLabel(.blue)
        _ = sidecars.failedCount
        try pull()
        lib.volumeDidUnmount(card)
        XCTAssertEqual(sidecars.failedCount, 1)
        try putBack()
        lib.open(dcim)
        XCTAssertNil(lib.pulledFolder, "opening a folder stops waiting for the card")
        waitUntil { !lib.isScanning }
        XCTAssertEqual(XMPSidecar.read(XMPSidecar.url(for: photos[0].url))?.label, .blue)
        XCTAssertEqual(lib.photos.first?.label, .blue)
        XCTAssertEqual(sidecars.failedCount, 0)
    }

    func testAReturningCardDoesNotReplaceAFolderOpenedMeanwhile() throws {
        let lib = library(try shoot(1, in: dcim), folder: dcim)
        lib.volumeDidUnmount(card)
        let other = dir.appendingPathComponent("other", isDirectory: true)
        _ = try shoot(2, in: other)
        lib.open(other)
        waitUntil { !lib.isScanning }
        mount(lib, card)
        XCTAssertEqual(lib.folderURL, other)
        XCTAssertEqual(lib.photos.count, 2)
    }

    /// The other folder may be opened while the card's photo is still being checked.
    func testAFolderOpenedWhileTheCardIsCheckedStaysOpen() throws {
        let lib = library(try shoot(1, in: dcim), folder: dcim)
        lib.volumeDidUnmount(card)
        let other = dir.appendingPathComponent("other", isDirectory: true)
        _ = try shoot(2, in: other)
        let done = expectation(description: "mount handled")
        lib.volumeDidMount(card) { done.fulfill() }
        lib.open(other)
        wait(for: [done], timeout: 5)
        waitUntil { !lib.isScanning }
        XCTAssertEqual(lib.folderURL, other)
    }

    func testACardWhoseFolderIsGoneIsNotReopened() throws {
        let photos = try shoot(1, in: dcim)
        let empty = card.appendingPathComponent("EMPTY", isDirectory: true)
        let lib = library(photos, folder: empty)                    // the photo is there, the folder isn't
        lib.volumeDidUnmount(card)
        mount(lib, card)
        XCTAssertFalse(lib.hasFolder)
        XCTAssertEqual(lib.pulledFolder, empty)
    }

    func testClosingAFolderThatIsGoneResetsTheScreenAndDoesNotWaitForACard() throws {
        let lib = library(try shoot(2, in: dcim), folder: dcim)
        lib.toggleUnlabeledOnly(); lib.toggleZoom(); lib.gridScrolledDown = true
        try pull()
        XCTAssertTrue(lib.closeFolderIfGone())
        XCTAssertEqual(lib.toast, "“DCIM” was moved or deleted outside Winnow, so it was closed.")
        XCTAssertNil(lib.pulledFolder)
        XCTAssertFalse(lib.filter.isActive || lib.zoomed || lib.gridScrolledDown || lib.hasFolder || lib.hasPhotos)
        XCTAssertEqual(lib.viewMode, .grid)
        XCTAssertEqual(lib.totalCount, 0)
        XCTAssertEqual(lib.selection, [])
        try putBack()
        mount(lib, card)
        XCTAssertFalse(lib.hasFolder)
    }

    func testPullingACardSaysSoAndResetsTheScreen() throws {
        let lib = library(try shoot(2, in: dcim), folder: dcim)
        lib.toggleUnlabeledOnly(); lib.toggleZoom()
        XCTAssertTrue(isObserved({ _ = lib.hasFolder }, when: { lib.volumeDidUnmount(card) }))
        XCTAssertEqual(lib.toast, "“CARD” was removed, so its photos were closed. Your labels are saved. Put it back in to carry on.")
        XCTAssertFalse(lib.filter.isActive || lib.zoomed || lib.hasFolder)
        XCTAssertEqual(lib.viewMode, .grid)
        XCTAssertEqual(lib.totalCount, 0)
    }

    // MARK: what a failed write says

    /// A read-only card gets a notice; a pulled one already has a better one, which the failed write must not replace.
    func testAFailedWriteIsReportedUnlessTheCardWasJustPulled() throws {
        let lib = reportingLibrary()
        fill(lib, try shoot(1, in: dcim), folder: dcim)
        defer { lib.closeFolder() }
        sidecars.resetErrorState()
        lib.setLabel(.red)
        _ = sidecars.failedCount
        try pull()
        sidecars.flush()
        waitUntil { lib.toast?.hasPrefix("Couldn't write XMP") == true }
        XCTAssertEqual(lib.toast?.hasPrefix("Couldn't write XMP"), true)

        sidecars.resetErrorState()
        lib.setLabel(.blue)
        lib.volumeDidUnmount(card)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(lib.toast?.contains("was removed"), true)
        try putBack()
        sidecars.retryFailed(under: card)
        XCTAssertEqual(XMPSidecar.read(XMPSidecar.url(for: dcim.appendingPathComponent("IMG_0000.ARW")))?.label, .blue)
    }

    private func reportingLibrary() -> Library { Library.shared }
}
