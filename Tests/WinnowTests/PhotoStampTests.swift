import XCTest
@testable import Winnow

/// `PhotoStamp` is the one "same photo" key. Its string form keys the image caches and job queues, and its JSON form
/// is saved in unwritten-sidecars.json, so both must stay exactly as they are.
final class PhotoStampTests: XCTestCase {

    func testTheKeyIsPathSizeAndModifiedSecond() {
        let stamp = PhotoStamp(path: "/Volumes/Untitled/DCIM/100MSDCF/DSC00001.ARW", size: 25_000_000,
                               modifiedSecond: 1_700_000_000)
        XCTAssertEqual(stamp.key, "/Volumes/Untitled/DCIM/100MSDCF/DSC00001.ARW|25000000|1700000000")
        XCTAssertEqual(PhotoStamp.path(fromKey: Substring(stamp.key)), stamp.path)
    }

    func testAPhotosStampIsItsPathSizeAndWholeModifiedSecond() {
        let url = URL(fileURLWithPath: "/Volumes/A|B/x.ARW")
        let photo = Photo(id: 3, url: url, name: "x.ARW", stem: "x", fileSize: 1234,
                          modified: Date(timeIntervalSince1970: 1_700_000_000.75), isRAW: true, companions: [], sidecar: nil)
        XCTAssertEqual(photo.stamp, PhotoStamp(path: "/Volumes/A|B/x.ARW", size: 1234, modifiedSecond: 1_700_000_000))
        XCTAssertEqual(photo.stamp.key, "/Volumes/A|B/x.ARW|1234|1700000000")
        XCTAssertEqual(PhotoStamp.path(fromKey: Substring(photo.stamp.key)), "/Volumes/A|B/x.ARW")
    }

    /// A label write saved before this type moved still loads after an update.
    func testASavedUnwrittenSidecarFromBeforeStillDecodes() throws {
        let saved = """
        {"/Volumes/Untitled/DCIM/100MSDCF/A.xmp":{"photo":{"path":"/Volumes/Untitled/DCIM/100MSDCF/A.ARW","size":100,\
        "modifiedSecond":1000000},"label":5,"rating":3,"rejected":false,"sidecarModified":-1}}
        """
        let jobs = try JSONDecoder().decode([String: SidecarWriter.Job].self, from: Data(saved.utf8))
        let job = try XCTUnwrap(jobs["/Volumes/Untitled/DCIM/100MSDCF/A.xmp"])
        XCTAssertEqual(job.photo, PhotoStamp(path: "/Volumes/Untitled/DCIM/100MSDCF/A.ARW", size: 100, modifiedSecond: 1_000_000))
        XCTAssertEqual(job.label, .blue)
        XCTAssertEqual(job.rating, 3)
        XCTAssertEqual(job.sidecarModified, -1)
    }

    /// And it is written in the same shape: no new fields an older Winnow would trip over.
    func testAStampEncodesAsJustItsThreeFields() throws {
        let data = try JSONEncoder().encode(PhotoStamp(path: "/a.ARW", size: 1, modifiedSecond: 2))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["path", "size", "modifiedSecond"])
    }
}
