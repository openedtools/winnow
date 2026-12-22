import XCTest
import Observation
@testable import Winnow

/// A library on real files, with the stores its marks go to.
class CullingTestCase: RealFilesTestCase {
    var marks: MarkStore { MarkStore.shared }
    var sidecars: SidecarWriter { SidecarWriter.shared }
    var unwrittenFile: URL { MarkStore.directoryOverride!.appendingPathComponent("unwritten-sidecars.json") }

    func newLibrary() -> Library { Library() }

    override func setUpWithError() throws {
        try super.setUpWithError()
        Pref.register()
        UserDefaults.standard.set(true, forKey: "writeSidecars")
        UserDefaults.standard.set(false, forKey: "advanceAfterLabel")
        UserDefaults.standard.set(false, forKey: "includeSubfolders")
    }

    override func tearDownWithError() throws {
        sidecars.flush()
        UserDefaults.standard.set(false, forKey: "writeSidecars")
        try super.tearDownWithError()
    }

    /// Photos whose files really have the size and modified time the library knows, as after a scan.
    func shoot(_ count: Int, in folder: URL) throws -> [Photo] {
        try (0..<count).map { id in
            let p = try realPhoto(id, in: folder)
            try FileManager.default.setAttributes([.modificationDate: p.modified], ofItemAtPath: p.url.path)
            return p
        }
    }

    func library(_ photos: [Photo], folder: URL? = nil) -> Library {
        let lib = newLibrary()
        fill(lib, photos, folder: folder)
        return lib
    }

    func fill(_ lib: Library, _ photos: [Photo], folder: URL? = nil) {
        lib.photos = photos
        lib.folderURL = folder ?? dir
        lib.recount()
        lib.rebuildVisible(preserveCursor: false)
        lib.setSelection([0], cursor: 0)
    }

    /// Whether SwiftUI, having read these values, would be told of the change.
    func isObserved(_ read: () -> Void, when act: () -> Void) -> Bool {
        let told = expectation(description: "told")
        told.assertForOverFulfill = false
        withObservationTracking(read) { told.fulfill() }
        act()
        return XCTWaiter.wait(for: [told], timeout: 0.05) == .completed
    }

    func sidecar(_ p: Photo) -> XMPSidecar.Values? { sidecars.flush(); return XMPSidecar.read(XMPSidecar.url(for: p.url)) }
}

final class CullingTests: CullingTestCase {

    // MARK: undo reaches the disk too

    func testUndoAndRedoAreWrittenToTheSidecarAndTheLocalStore() throws {
        let photos = try shoot(1, in: dir), p = photos[0]
        let lib = library(photos)
        lib.setLabel(.red); lib.setRating(3)
        XCTAssertEqual(sidecar(p)?.label, .red)
        XCTAssertEqual(sidecar(p)?.rating, 3)

        lib.undo()
        XCTAssertEqual(sidecar(p)?.label, .red)
        XCTAssertEqual(marks.state(for: p.fingerprint), MarkState(label: ColorLabel.red.rawValue, rating: 0, rejected: false))
        lib.undo()
        sidecars.flush()
        XCTAssertFalse(exists(XMPSidecar.url(for: p.url)), "nothing left to say: Winnow's own sidecar goes")
        XCTAssertNil(marks.state(for: p.fingerprint))
        lib.redo(); lib.redo()
        XCTAssertEqual(sidecar(p)?.label, .red)
        XCTAssertEqual(sidecar(p)?.rating, 3)
        XCTAssertEqual(marks.state(for: p.fingerprint), MarkState(label: ColorLabel.red.rawValue, rating: 3, rejected: false))
    }

    func testARejectIsWrittenAndUndoBringsTheRatingBack() throws {
        let photos = try shoot(1, in: dir), p = photos[0]
        let lib = library(photos)
        lib.setRating(4); lib.toggleReject()
        XCTAssertEqual(sidecar(p)?.rating, -1)
        lib.setRating(2)
        XCTAssertFalse(lib.photos[0].rejected)
        lib.undo()
        XCTAssertTrue(lib.photos[0].rejected)
        lib.undo()
        XCTAssertEqual(lib.photos[0].rating, 4)
        XCTAssertEqual(sidecar(p)?.rating, 4)
    }

    func testWithSidecarsOffOnlyTheLocalStoreIsWritten() throws {
        UserDefaults.standard.set(false, forKey: "writeSidecars")
        let photos = try shoot(1, in: dir), p = photos[0]
        let lib = library(photos)
        lib.setLabel(.green)
        XCTAssertNil(sidecar(p))
        XCTAssertEqual(marks.state(for: p.fingerprint)?.label, ColorLabel.green.rawValue)
    }

    func testMarkingNeverTouchesTheOriginals() throws {
        let photos = try shoot(3, in: dir)
        let bytes = try photos.map { try Data(contentsOf: $0.url) }
        let lib = library(photos)
        lib.selectAll()
        lib.setLabel(.blue); lib.setRating(5); lib.toggleReject(); lib.undo(); lib.redo(); lib.undo()
        sidecars.flush()
        for (p, before) in zip(photos, bytes) {
            XCTAssertEqual(try Data(contentsOf: p.url), before)
            XCTAssertTrue(p.stamp.isPresent, "same size and modified time")
        }
    }

    // MARK: undo steps

    func testUndoTakesBackAWholeSelectionAndSelectsItAgain() throws {
        let lib = library(try shoot(5, in: dir))
        lib.click(id: 1, shift: false, command: false); lib.setLabel(.blue)
        lib.click(id: 3, shift: true, command: false); lib.setLabel(.red)          // 1 was blue, 2 and 3 unlabeled
        lib.click(id: 4, shift: false, command: false)
        lib.undo()
        XCTAssertEqual(lib.photos.map(\.label), [nil, .blue, nil, nil, nil])
        XCTAssertEqual(lib.selection, [1, 2, 3])
        XCTAssertEqual(lib.cursorID, 1)
        XCTAssertEqual(lib.toast, "Undo · 3 photos")
        XCTAssertEqual(lib.labeledCount, 1)
        XCTAssertEqual(lib.unlabeledCount, 4)
        lib.redo()
        XCTAssertEqual(lib.photos.map(\.label), [nil, .red, .red, .red, nil])
        XCTAssertEqual(lib.toast, "Redo · 3 photos")
    }

    func testAMarkThatChangesNothingIsNotAnUndoStep() throws {
        let lib = library(try shoot(2, in: dir))
        lib.setRating(0)
        lib.setLabel(nil, toggle: false)
        XCTAssertFalse(lib.canUndo)
        XCTAssertEqual(lib.toast, "Label cleared", "it still answers the key")

        lib.setLabel(.red)
        lib.setLabel(.red, toggle: false)
        lib.click(id: 1, shift: true, command: false)
        lib.setLabel(.red)                                                         // only photo 1 changes
        lib.undo()
        XCTAssertEqual(lib.toast, "Undo · 1 photo")
        XCTAssertEqual(lib.selection, [1])
        XCTAssertEqual(lib.photos.map(\.label), [.red, nil])
    }

    func testAMarkThatChangesNothingKeepsRedo() throws {
        let lib = library(try shoot(1, in: dir))
        lib.setLabel(.red); lib.undo()
        lib.setRating(0)
        XCTAssertTrue(lib.canRedo)
    }

    func testUndoWithNothingToUndoDoesNothing() throws {
        let lib = library(try shoot(2, in: dir))
        let revision = lib.revision
        lib.undo(); lib.redo()
        XCTAssertNil(lib.toast)
        XCTAssertEqual(lib.revision, revision)
    }

    func testUndoKeepsTheLast500Steps() {
        UserDefaults.standard.set(false, forKey: "writeSidecars")
        let lib = library([photo(0)])
        for i in 0..<502 { lib.setRating(i % 2 == 0 ? 1 : 2) }
        var steps = 0
        while lib.canUndo { lib.undo(); steps += 1 }
        XCTAssertEqual(steps, 500)
        XCTAssertEqual(lib.photos[0].rating, 2, "the two oldest changes stay")
    }

    func testUndoOfAPhotoHiddenByTheFilterLeavesTheSelectionAlone() throws {
        let lib = library(try shoot(3, in: dir))
        lib.setLabel(.red)
        lib.toggleUnlabeledOnly()
        lib.click(id: 2, shift: false, command: false)
        lib.undo()                                                                 // 0 is unlabeled again: back in view
        XCTAssertEqual(lib.visible, [0, 1, 2])
        XCTAssertEqual(lib.selection, [0])
        lib.click(id: 2, shift: false, command: false)
        lib.redo()                                                                 // 0 leaves the filter
        XCTAssertEqual(lib.visible, [1, 2])
        XCTAssertEqual(lib.selection, [2])
        XCTAssertEqual(lib.cursorID, 2)
    }

    func testUndoIsForgottenWhenAFolderOpensOrPhotosAreRemoved() throws {
        let shootDir = dir.appendingPathComponent("shoot", isDirectory: true)
        let photos = try shoot(3, in: shootDir)
        let lib = library(photos, folder: shootDir)
        lib.setLabel(.red); lib.setRating(1); lib.undo()
        XCTAssertTrue(lib.canUndo && lib.canRedo)
        lib.removePhotos([photos[1].stamp])
        XCTAssertFalse(lib.canUndo || lib.canRedo)

        lib.setLabel(.blue); lib.setRating(1); lib.undo()
        XCTAssertTrue(lib.canUndo && lib.canRedo)
        lib.open(shootDir)
        waitUntil { !lib.isScanning }
        XCTAssertFalse(lib.canUndo || lib.canRedo)
        XCTAssertEqual(lib.photos.count, 3)
    }

    // MARK: messages

    func testMarkMessages() throws {
        let lib = library(try shoot(2, in: dir))
        lib.setLabel(.red); XCTAssertEqual(lib.toast, "Red")
        lib.setLabel(.red); XCTAssertEqual(lib.toast, "Label cleared")
        lib.setRating(3); XCTAssertEqual(lib.toast, "★★★")
        lib.setRating(3); XCTAssertEqual(lib.toast, "Rating cleared")
        lib.selectAll()
        lib.toggleReject(); XCTAssertEqual(lib.toast, "Rejected · 2 photos")
        lib.toggleReject(); XCTAssertEqual(lib.toast, "Un-rejected · 2 photos")
    }

    // MARK: SwiftUI is told

    /// Views read these through `Library`; a change must reach them wherever the value is kept.
    func testAMarkTellsTheViewsThatShowIt() throws {
        let lib = library(try shoot(2, in: dir))
        func isTold(_ what: String, _ read: () -> Void, when act: () -> Void) {
            XCTAssertTrue(isObserved(read, when: act), what)
        }
        isTold("canUndo", { _ = lib.canUndo }) { lib.setLabel(.red) }
        isTold("canRedo", { _ = lib.canRedo }) { lib.undo() }
        isTold("canUndo after undo", { _ = lib.canUndo }) { lib.redo() }
        isTold("labelCounts", { _ = lib.labelCounts }) { lib.setLabel(.blue) }
        isTold("labeledCount", { _ = lib.labeledCount }) { lib.setLabel(.blue) }
        isTold("rejectedCount", { _ = lib.rejectedCount }) { lib.toggleReject() }
        isTold("revision", { _ = lib.revision }) { lib.setRating(2) }
        isTold("toast", { _ = lib.toast }) { lib.setRating(4) }
    }

    /// The grid redraws only the photos that changed, or reloads when a filter may have moved them.
    func testTheGridHearsExactlyWhichPhotosChanged() throws {
        final class Sink: GridEventSink {
            var changed: [[Int]] = [], reloads = 0
            func libraryReloaded() { reloads += 1 }
            func libraryItemsChanged(_ ids: [Int]) { changed.append(ids) }
            func librarySelectionChanged(_ ids: Set<Int>, scrollToCursor: Bool) {}
            func scrollToTop() {}
        }
        let lib = library(try shoot(3, in: dir)), sink = Sink()
        lib.grid = sink
        lib.click(id: 2, shift: true, command: false)
        lib.setLabel(.red)
        XCTAssertEqual(sink.changed, [[0, 1, 2]])
        lib.undo()
        XCTAssertEqual(sink.changed, [[0, 1, 2], [0, 1, 2]])
        XCTAssertEqual(sink.reloads, 0)
        lib.toggleUnlabeledOnly()
        let before = sink.reloads
        lib.setRating(1)
        XCTAssertEqual(sink.reloads, before + 1)
        XCTAssertEqual(sink.changed.count, 2)
    }
}
