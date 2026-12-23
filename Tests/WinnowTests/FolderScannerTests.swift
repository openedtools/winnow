import XCTest
@testable import Winnow

final class FolderScannerTests: TempDirTestCase {

    /// The fast walker must see exactly what FileManager's enumerator saw: same paths, sizes and modified seconds,
    /// because saved labels are keyed on name, size and modified time.
    func testFastListingMatchesFileManager() throws {
        let fm = FileManager.default
        try touch("A.ARW", bytes: 10); try touch("Ünïcode name 2.ARW", bytes: 20); try touch(".hidden.ARW")
        let sub = dir.appendingPathComponent("100MSDCF"); try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try touch("B.ARW", bytes: 30, in: sub); try touch("B.xmp", in: sub)
        let deep = sub.appendingPathComponent("nested"); try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try touch("C.NEF", bytes: 40, in: deep)
        let hiddenDir = dir.appendingPathComponent(".Trashes"); try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try touch("D.ARW", in: hiddenDir)
        let package = dir.appendingPathComponent("Viewer.app/Contents"); try fm.createDirectory(at: package, withIntermediateDirectories: true)
        try touch("E.jpg", in: package)
        // The hidden flag (a FAT card's "hidden" attribute): a flagged file and a flagged folder's contents.
        let flagged = try touch("F.ARW", bytes: 50)
        let flaggedDir = dir.appendingPathComponent("SYSTEM"); try fm.createDirectory(at: flaggedDir, withIntermediateDirectories: true)
        try touch("G.ARW", in: flaggedDir)
        for url in [flagged, flaggedDir] { XCTAssertEqual(chflags(url.path, UInt32(UF_HIDDEN)), 0) }
        try fm.createSymbolicLink(at: dir.appendingPathComponent("link.ARW"), withDestinationURL: dir.appendingPathComponent("A.ARW"))
        try fm.createSymbolicLink(at: dir.appendingPathComponent("linkdir"), withDestinationURL: sub)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000.75)],
                             ofItemAtPath: dir.appendingPathComponent("A.ARW").path)

        for recursive in [false, true] {
            let fast = FolderScanner.listFiles(dir, recursive: recursive)
                .map { "\($0.path)|\($0.size)|\(Int($0.modified.timeIntervalSince1970))" }.sorted()
            XCTAssertEqual(fast, referenceListing(recursive: recursive), "recursive: \(recursive)")
        }
        XCTAssertEqual(FolderScanner.listFiles(dir, recursive: true).count, 5)   // A, Ünïcode, B.ARW, B.xmp, C; not D, E or the links
    }

    /// What the scanner did before: FileManager's enumerator.
    private func referenceListing(recursive: Bool) -> [String] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let walker = FileManager.default.enumerator(at: dir.standardizedFileURL, includingPropertiesForKeys: keys,
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])!
        var out: [String] = []
        for case let url as URL in walker {
            let v = try? url.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true { if !recursive { walker.skipDescendants() }; continue }
            guard v?.isRegularFile == true else { continue }
            out.append("\(url.path)|\(v?.fileSize ?? 0)|\(Int((v?.contentModificationDate ?? .distantPast).timeIntervalSince1970))")
        }
        return out.sorted()
    }

    func testFindsSupportedFilesAndIgnoresJunk() throws {
        try touch("DSC0001.ARW"); try touch("DSC0002.CR3"); try touch("DSC0003.jpg")
        try touch("notes.txt"); try touch("movie.mov"); try touch(".hidden.ARW"); try touch("._DSC0001.ARW")
        let photos = FolderScanner.scan(dir, recursive: false, marks: marks)
        XCTAssertEqual(photos.map(\.name), ["DSC0001.ARW", "DSC0002.CR3", "DSC0003.jpg"])
    }

    func testSortsNaturally() throws {
        try touch("IMG_10.ARW"); try touch("IMG_2.ARW"); try touch("IMG_1.ARW")
        XCTAssertEqual(FolderScanner.scan(dir, recursive: false, marks: marks).map(\.name), ["IMG_1.ARW", "IMG_2.ARW", "IMG_10.ARW"])
    }

    func testRawPlusJpegCollapsesIntoOnePhoto() throws {
        try touch("A.ARW"); try touch("A.JPG"); try touch("B.ARW"); try touch("C.jpg")
        let photos = FolderScanner.scan(dir, recursive: false, marks: marks)
        XCTAssertEqual(photos.map(\.name), ["A.ARW", "B.ARW", "C.jpg"])
        XCTAssertEqual(photos[0].companions.map(\.lastPathComponent), ["A.JPG"])
        XCTAssertTrue(photos[1].companions.isEmpty)
        XCTAssertFalse(photos[2].isRAW)
    }

    func testRecursiveFlag() throws {
        try touch("top.ARW"); try touch("100MSDCF/inner.ARW")
        XCTAssertEqual(FolderScanner.scan(dir, recursive: false, marks: marks).count, 1)
        XCTAssertEqual(FolderScanner.scan(dir, recursive: true, marks: marks).count, 2)
    }

    func testRestoresDecisionsFromSidecar() throws {
        try touch("A.ARW"); try touch("B.ARW"); try touch("C.ARW")
        try XMPSidecar.write(to: dir.appendingPathComponent("A.xmp"), label: .red, rating: 4, rejected: false)
        try XMPSidecar.write(to: dir.appendingPathComponent("B.xmp"), label: nil, rating: 0, rejected: true)
        let photos = FolderScanner.scan(dir, recursive: false, marks: marks)
        XCTAssertEqual(photos[0].label, .red); XCTAssertEqual(photos[0].rating, 4)
        XCTAssertTrue(photos[1].rejected)
        XCTAssertNil(photos[2].label); XCTAssertEqual(photos[2].rating, 0)
        XCTAssertNotNil(photos[0].sidecar)
        XCTAssertNil(photos[2].sidecar)
    }

    func testFindsDarktableStyleSidecars() throws {
        try touch("A.ARW")
        try XMPSidecar.write(to: dir.appendingPathComponent("A.ARW.xmp"), label: .blue, rating: 0, rejected: false)
        let photo = try XCTUnwrap(FolderScanner.scan(dir, recursive: false, marks: marks).first)
        XCTAssertEqual(photo.label, .blue)
    }

    func testIdsAreIndicesIntoTheArray() throws {
        try touch("A.ARW"); try touch("B.ARW"); try touch("C.ARW")
        let photos = FolderScanner.scan(dir, recursive: false, marks: marks)
        XCTAssertEqual(photos.map(\.id), [0, 1, 2])
    }
}
