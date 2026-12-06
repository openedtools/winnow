import XCTest
@testable import Winnow

final class FolderScannerTests: TempDirTestCase {

    func testFindsSupportedFilesAndIgnoresJunk() throws {
        try touch("DSC0001.ARW"); try touch("DSC0002.CR3"); try touch("DSC0003.jpg")
        try touch("notes.txt"); try touch("movie.mov"); try touch(".hidden.ARW"); try touch("._DSC0001.ARW")
        let photos = FolderScanner.scan(dir, recursive: false)
        XCTAssertEqual(photos.map(\.name), ["DSC0001.ARW", "DSC0002.CR3", "DSC0003.jpg"])
    }

    func testSortsNaturally() throws {
        try touch("IMG_10.ARW"); try touch("IMG_2.ARW"); try touch("IMG_1.ARW")
        XCTAssertEqual(FolderScanner.scan(dir, recursive: false).map(\.name), ["IMG_1.ARW", "IMG_2.ARW", "IMG_10.ARW"])
    }

    func testRawPlusJpegCollapsesIntoOnePhoto() throws {
        try touch("A.ARW"); try touch("A.JPG"); try touch("B.ARW"); try touch("C.jpg")
        let photos = FolderScanner.scan(dir, recursive: false)
        XCTAssertEqual(photos.map(\.name), ["A.ARW", "B.ARW", "C.jpg"])
        XCTAssertEqual(photos[0].companions.map(\.lastPathComponent), ["A.JPG"])
        XCTAssertTrue(photos[1].companions.isEmpty)
        XCTAssertFalse(photos[2].isRAW)
    }

    func testRecursiveFlag() throws {
        try touch("top.ARW"); try touch("100MSDCF/inner.ARW")
        XCTAssertEqual(FolderScanner.scan(dir, recursive: false).count, 1)
        XCTAssertEqual(FolderScanner.scan(dir, recursive: true).count, 2)
    }

    func testRestoresDecisionsFromSidecar() throws {
        try touch("A.ARW"); try touch("B.ARW"); try touch("C.ARW")
        try XMPSidecar.write(to: dir.appendingPathComponent("A.xmp"), label: .red, rating: 4, rejected: false)
        try XMPSidecar.write(to: dir.appendingPathComponent("B.xmp"), label: nil, rating: 0, rejected: true)
        let photos = FolderScanner.scan(dir, recursive: false)
        XCTAssertEqual(photos[0].label, .red); XCTAssertEqual(photos[0].rating, 4)
        XCTAssertTrue(photos[1].rejected)
        XCTAssertNil(photos[2].label); XCTAssertEqual(photos[2].rating, 0)
        XCTAssertNotNil(photos[0].sidecar)
        XCTAssertNil(photos[2].sidecar)
    }

    func testFindsDarktableStyleSidecars() throws {
        try touch("A.ARW")
        try XMPSidecar.write(to: dir.appendingPathComponent("A.ARW.xmp"), label: .blue, rating: 0, rejected: false)
        let photo = try XCTUnwrap(FolderScanner.scan(dir, recursive: false).first)
        XCTAssertEqual(photo.label, .blue)
    }

    func testIdsAreIndicesIntoTheArray() throws {
        try touch("A.ARW"); try touch("B.ARW"); try touch("C.ARW")
        let photos = FolderScanner.scan(dir, recursive: false)
        XCTAssertEqual(photos.map(\.id), [0, 1, 2])
    }
}
