import XCTest
@testable import Winnow

final class CameraHistoryTests: TempDirTestCase {
    private var file: URL { dir.appendingPathComponent("sub/history.txt") }

    func testRemembersAcrossLaunchesAndPointsOutTheRest() {
        let first = CameraHistory(file: file)
        first.add("a|1"); first.add("b|2"); first.add("a|1")
        let next = CameraHistory(file: file)
        XCTAssertTrue(next.has("a|1") && next.has("b|2"))
        XCTAssertEqual(next.new(among: ["a|1", "b|2", "c|3"]), ["c|3"])
        XCTAssertEqual(next.new(among: ["a|1"]), [], "nothing new")
    }

    func testAFirstVisitCallsNothingNew() {
        XCTAssertEqual(CameraHistory(file: file).new(among: ["a", "b"]), [])
    }

    func testALineCutShortCostsOnlyItself() throws {
        CameraHistory(file: file).add("whole")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data("\nhal".utf8)); try handle.close()
        CameraHistory(file: file).add("after")
        let next = CameraHistory(file: file)
        XCTAssertTrue(next.has("whole") && next.has("after"))
        XCTAssertFalse(next.has("half"))
    }

    func testANameWithALineBreakStaysOnePhoto() {
        CameraHistory(file: file).add("odd\nname")
        XCTAssertTrue(CameraHistory(file: file).has("odd\nname"))
        XCTAssertFalse(CameraHistory(file: file).has("odd"))
    }
}
