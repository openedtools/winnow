import XCTest
import Foundation
@testable import Winnow

/// Each test gets its own scratch directory, removed afterwards.
class TempDirTestCase: XCTestCase {
    var dir: URL!
    /// Winnow's own records for this test alone: marks, unwritten sidecars, cached thumbnails.
    private(set) var records: URL!
    private(set) var marks: MarkStore!
    private(set) var sidecars: SidecarWriter!
    private var pipeline: ImagePipeline!

    var unwrittenFile: URL { records.appendingPathComponent("unwritten-sidecars.json") }

    func newLibrary() -> Library { Library(marks: marks, sidecars: sidecars, pipeline: pipeline) }

    override class func setUp() {
        super.setUp()
        // Tests use their own stores (below). Should one reach a shared store anyway, it still must never touch the
        // user's real label database.
        if MarkStore.directoryOverride == nil {
            MarkStore.directoryOverride = FileManager.default.temporaryDirectory
                .appendingPathComponent("winnow-tests-\(UUID().uuidString)", isDirectory: true)
        }
    }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("winnow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        records = FileManager.default.temporaryDirectory.appendingPathComponent("winnow-records-\(UUID().uuidString)", isDirectory: true)
        marks = MarkStore(directory: records)
        sidecars = SidecarWriter(failedFile: unwrittenFile)
        pipeline = ImagePipeline(directory: records.appendingPathComponent("thumbs", isDirectory: true))
    }

    override func tearDownWithError() throws {
        sidecars.flush(); marks.flush()                 // nothing left to write once the folders are gone
        pipeline.resetForNewFolder()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: records)
    }

    @discardableResult
    func touch(_ name: String, bytes: Int = 16, in folder: URL? = nil) throws -> URL {
        let url = (folder ?? dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    @discardableResult
    func write(_ name: String, _ text: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func photo(_ id: Int, _ name: String = "", label: ColorLabel? = nil, rating: Int = 0, rejected: Bool = false) -> Photo {
        let n = name.isEmpty ? String(format: "IMG_%04d.ARW", id) : name
        var p = Photo(id: id, url: dir.appendingPathComponent(n), name: n,
                      stem: (n as NSString).deletingPathExtension, fileSize: 100, modified: Date(timeIntervalSince1970: 1_000_000 + Double(id)), isRAW: true)
        p.label = label; p.rating = rating; p.rejected = rejected
        return p
    }
}
