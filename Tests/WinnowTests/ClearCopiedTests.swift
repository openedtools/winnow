import XCTest
@testable import Winnow

/// Deleting the originals of copied photos. Every test asks the same thing: can a photo be lost?
final class ClearCopiedTests: TempDirTestCase {
    private var card: URL { dir.appendingPathComponent("card") }
    private var dest: URL { dir.appendingPathComponent("dest") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
    }

    /// RAW + JPG + labels file on the "card", with contents that differ from photo to photo.
    private func shoot(_ stem: String, id: Int) throws -> Photo {
        let raw = try write("card/\(stem).ARW", String(repeating: "raw \(stem) ", count: 50_000))
        let jpg = try write("card/\(stem).JPG", "jpg \(stem)")
        let xmp = try write("card/\(stem).xmp", "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>")
        let values = try raw.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return Photo(id: id, url: raw, name: "\(stem).ARW", stem: stem, fileSize: Int64(values.fileSize!),
                     modified: values.contentModificationDate!, isRAW: true, companions: [jpg], sidecar: xmp)
    }

    private func copy(_ photos: [Photo], options: ExportJob.Options = .init()) -> [CopyReceipt] {
        let job = ExportJob()
        job.start(photos: photos, to: dest, options: options)
        wait { job.state != .running }
        return job.receipts
    }

    private func wait(_ done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private var left: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: card.path)) ?? []).sorted() }

    func testCopiedPhotosGoWithAllTheirFiles() throws {
        let receipts = copy([try shoot("A", id: 0), try shoot("B", id: 1)])
        XCTAssertEqual(receipts.count, 2)
        let outcome = CardCleaner.deleteCopied(receipts)
        XCTAssertEqual(outcome.deleted, [0, 1]); XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(left, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("A.ARW").path))
    }

    func testOneWrongByteInTheMiddleKeepsThePhoto() throws {
        let receipts = copy([try shoot("A", id: 0), try shoot("B", id: 1)])
        let handle = try FileHandle(forWritingTo: dest.appendingPathComponent("A.ARW"))
        try handle.seek(toOffset: 200_000); try handle.write(contentsOf: Data("X".utf8)); try handle.close()
        let outcome = CardCleaner.deleteCopied(receipts)
        XCTAssertEqual(outcome.deleted, [1]); XCTAssertEqual(outcome.failures.count, 1)
        XCTAssertEqual(left, ["A.ARW", "A.JPG", "A.xmp"])
    }

    func testAMissingOrShortCopyOfAnyFileKeepsThePhoto() throws {
        let receipts = copy([try shoot("A", id: 0), try shoot("B", id: 1), try shoot("C", id: 2), try shoot("D", id: 3)])
        try FileManager.default.removeItem(at: dest.appendingPathComponent("A.ARW"))
        try FileManager.default.removeItem(at: dest.appendingPathComponent("B.JPG"))
        try FileManager.default.removeItem(at: dest.appendingPathComponent("C.xmp"))
        try Data("jp".utf8).write(to: dest.appendingPathComponent("D.JPG"))
        XCTAssertEqual(CardCleaner.deleteCopied(receipts).deleted, [])
        XCTAssertEqual(left.count, 12)
    }

    func testTheSameFileUnderAnotherNameIsNotACopy() throws {
        let photo = try shoot("A", id: 0)
        let link = dir.appendingPathComponent("link.ARW")
        try FileManager.default.linkItem(at: photo.url, to: link)
        XCTAssertFalse(CardCleaner.sameBytes(photo.url, link))
        XCTAssertFalse(CardCleaner.sameBytes(photo.url, photo.url))
    }

    func testStopKeepsTheRest() throws {
        let receipts = copy([try shoot("A", id: 0), try shoot("B", id: 1)])
        var current = 0
        let outcome = CardCleaner.deleteCopied(receipts, goOn: { current < 1 }) { current = $0 }
        XCTAssertEqual(outcome.deleted, [0]); XCTAssertEqual(outcome.failures, [], "stopping is not a problem to report")
        XCTAssertEqual(left, ["B.ARW", "B.JPG", "B.xmp"])
    }

    func testJPEGsAndCopiesWithoutTheJPGGiveNoReceipt() throws {
        var noJPG = ExportJob.Options(); noJPG.includeCompanions = false
        XCTAssertEqual(copy([try shoot("A", id: 0)], options: noJPG).count, 0)
    }

    func testAMarkMadeAfterTheCopyKeepsThePhotoOffTheList() throws {
        for name in ["A", "B"] { _ = try shoot(name, id: 0) }
        let lib = newLibrary()
        lib.open(card)
        wait { !lib.isScanning && lib.photos.count == 2 }
        lib.copyPhotos(ids: [0, 1], to: dest)
        wait { lib.copyJob == nil }
        XCTAssertEqual(lib.clearable.count, 2)
        lib.setSelection([0], cursor: 0); lib.setRating(5)
        XCTAssertEqual(lib.clearable.map(\.photo.name), ["B.ARW"])
        var finished = false
        lib.deleteCopied(lib.clearable, goOn: { true }, progress: { _ in }) { _ in finished = true }
        wait { finished }
        XCTAssertEqual(lib.photos.map(\.name), ["A.ARW"])
        XCTAssertTrue(left.contains("A.ARW") && !left.contains("B.ARW"))
        XCTAssertTrue(lib.clearable.isEmpty)
    }
}
