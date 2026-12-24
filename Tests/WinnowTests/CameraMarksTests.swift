import XCTest
@testable import Winnow

final class CameraMarksTests: TempDirTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaults.standard.set(true, forKey: "writeSidecars")
    }
    override func tearDownWithError() throws {
        UserDefaults.standard.removeObject(forKey: "writeSidecars")
        try super.tearDownWithError()
    }

    private var store: URL { dir.appendingPathComponent("store/camera-marks.json") }
    private func photo(_ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("photo \(name)".utf8).write(to: url)
        return url
    }
    private let red = MarkState(label: 1, rating: 0, rejected: false)
    private let green = MarkState(label: 4, rating: 0, rejected: false)

    func testMarksFollowTheSameRulesAsTheLibrary() {
        XCTAssertEqual(MarkState.none.applying(.label(.red)), red)
        XCTAssertEqual(red.applying(.label(.red)), .none)
        XCTAssertEqual(red.applying(.label(.green)), green)
        let rejected = red.applying(.stars(3)).applying(.reject)
        XCTAssertEqual(rejected, MarkState(label: 1, rating: 3, rejected: true))
        XCTAssertFalse(rejected.isKeeper)
        XCTAssertEqual(rejected.applying(.stars(3)), MarkState(label: 1, rating: 3, rejected: false))
        XCTAssertEqual(MarkState.none.applying(.stars(3)).applying(.stars(3)), .none)
        XCTAssertFalse(MarkState.none.isKeeper)
    }

    func testSeveralMarksAreSavedAndForgottenTogether() {
        let marks = CameraMarks(file: store)
        XCTAssertTrue(marks.set(["a": .init(marks: red, pending: false), "b": .init(marks: green, pending: false)]))
        XCTAssertTrue(marks.set(["a": nil, "c": .init(marks: red, pending: false)]))
        XCTAssertEqual(CameraMarks(file: store).all.mapValues(\.marks), ["b": green, "c": red])
    }

    func testMarksSurviveClosingTheApp() {
        let key = CameraMarks.key(model: "ILCE-7M2", title: "DSC1.JPG", date: "2026-12-20T10:00:00", size: 5)
        XCTAssertTrue(CameraMarks(file: store).set(.init(marks: red, pending: true), for: key))
        let again = CameraMarks(file: store)
        XCTAssertEqual(again.marks(key), red)
        // Cameras restart their numbering: the same name on another day is another photo.
        XCTAssertEqual(again.marks(CameraMarks.key(model: "ILCE-7M2", title: "DSC1.JPG", date: "2026-12-21T10:00:00", size: 5)), .none)
    }

    func testADownloadOpensWithItsMarks() throws {
        let marks = CameraMarks(file: store), file = try photo("DSC1.JPG")
        marks.set(.init(marks: MarkState(label: 4, rating: 5, rejected: false), pending: true), for: "a")
        try marks.carry("a", to: file, isNew: true)
        XCTAssertEqual(marks["a"]?.pending, false)
        XCTAssertEqual(XMPSidecar.read(XMPSidecar.url(for: file))?.label, .green)
        // Winnow's own record alone is enough, for when sidecars are off.
        try FileManager.default.removeItem(at: XMPSidecar.url(for: file))
        let found = FolderScanner.scan(dir, recursive: false).first { $0.name == "DSC1.JPG" }
        XCTAssertEqual(found?.markState, MarkState(label: 4, rating: 5, rejected: false))
    }

    func testAnEarlierCopyKeepsItsOwnMarksUnlessTheCamerasAreNewer() throws {
        let marks = CameraMarks(file: store), file = try photo("DSC2.JPG")
        marks.set(.init(marks: red, pending: true), for: "a")
        try marks.carry("a", to: file, isNew: true)
        try green.save(for: file)                                   // marked again after the download
        try marks.carry("a", to: file, isNew: false)
        XCTAssertEqual(XMPSidecar.read(XMPSidecar.url(for: file))?.label, .green)
        marks.set(.init(marks: red, pending: true), for: "a")       // then marked again in the camera's list
        try marks.carry("a", to: file, isNew: false)
        XCTAssertEqual(XMPSidecar.read(XMPSidecar.url(for: file))?.label, .red)
    }

    func testAPhotoNeverMarkedIsLeftAlone() throws {
        let file = try photo("DSC3.JPG")
        try CameraMarks(file: store).carry("nothing", to: file, isNew: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: XMPSidecar.url(for: file).path))
    }
}
