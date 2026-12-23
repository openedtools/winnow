import XCTest
@testable import Winnow

final class CardMarksTests: TempDirTestCase {
    private let green = MarkState(label: 4, rating: 0, rejected: false)
    private let reject = MarkState(label: nil, rating: 0, rejected: true)
    private let taken = "2026:12:20 10:00:00"

    private func card(_ name: String, size: Int64 = 24_000_000, companions: [URL] = []) -> Photo {
        let url = dir.appendingPathComponent(name)
        return Photo(id: 0, url: url, name: name, stem: url.deletingPathExtension().lastPathComponent, fileSize: size,
                     modified: Date(timeIntervalSince1970: 0), isRAW: FileKinds.isRAW(url.pathExtension), companions: companions)
    }
    private func seen(_ items: [(title: String, date: String?, size: Int64?, marks: MarkState)]) -> CameraMarks {
        let marks = CameraMarks(file: dir.appendingPathComponent("\(UUID().uuidString).json"))
        for i in items { marks.set(.init(marks: i.marks, pending: false), for: CameraMarks.key(model: "ILCE-7M2", title: i.title, date: i.date, size: i.size)) }
        return marks
    }
    private func found(_ marks: CameraMarks, _ photo: Photo, taken: String? = nil) -> MarkState? {
        let date = ExifReader.parseDate(taken ?? self.taken)
        return marks.found(on: [photo]) { _ in PhotoMeta(captured: date, size: .zero) }[photo.url]
    }

    func testTheRAWOnTheCardGetsTheMarksOfItsPreview() {
        let marks = seen([("DSC1.JPG", "2026-12-20T10:00:00", 5, green)])
        XCTAssertEqual(found(marks, card("DSC1.ARW")), green)
        XCTAssertEqual(found(seen([("DSC1.JPG", "2026-12-20T10:00:02+09:00", 5, reject)]), card("dsc1.arw")), reject)
    }

    func testTheSameNameFromAnotherTimeIsAnotherPhoto() {
        let marks = seen([("DSC1.JPG", "2026-12-20T10:00:03", 5, green)])
        XCTAssertNil(found(marks, card("DSC1.ARW")))
        XCTAssertNil(found(marks, card("DSC2.ARW"), taken: "2026:12:20 10:00:03"))
        XCTAssertNil(marks.found(on: [card("DSC1.ARW")]) { _ in nil }[card("DSC1.ARW").url], "no capture time, no match")
        XCTAssertNil(found(seen([("DSC1.JPG", nil, 5, green)]), card("DSC1.JPG", size: 5)))
    }

    func testWithOnlyADayTheSizeMustMatchToTheByte() throws {
        let marks = seen([("DSC1.JPG", "2026-12-20", 5, green)])
        XCTAssertEqual(found(marks, card("DSC1.JPG", size: 5)), green)
        XCTAssertNil(found(marks, card("DSC1.JPG", size: 6)))
        XCTAssertNil(found(marks, card("DSC1.JPG", size: 5), taken: "2026:12:21 10:00:00"))
        let jpeg = dir.appendingPathComponent("DSC1.JPG")
        try Data("12345".utf8).write(to: jpeg)
        XCTAssertEqual(found(marks, card("DSC1.ARW", companions: [jpeg])), green)
    }

    func testAPhotoAlreadyMarkedOnTheCardIsNotOffered() {
        var photo = card("DSC1.ARW"); photo.rating = 2
        XCTAssertNil(found(seen([("DSC1.JPG", "2026-12-20T10:00:00", 5, green)]), photo))
    }

    func testRAWAndJPEGMarkedDifferently() {
        let time = "2026-12-20T10:00:00"
        let both = seen([("DSC1.JPG", time, 5, green), ("DSC1.ARW", time, 9, reject)])
        XCTAssertEqual(found(both, card("DSC1.ARW")), reject)
        XCTAssertNil(found(both, card("DSC1.HEIC")))
    }

    func testAddingMarksIsOneUndoAndLeavesNewerMarksAlone() {
        Pref.register()
        UserDefaults.standard.set(false, forKey: "writeSidecars")
        defer { UserDefaults.standard.removeObject(forKey: "writeSidecars") }
        let lib = Library()
        lib.photos = (0..<3).map { photo($0) }
        lib.rebuildVisible(preserveCursor: false)
        lib.photos[1].rating = 5
        lib.addMarks([lib.photos[0].url: green, lib.photos[1].url: reject, lib.photos[2].url: reject])
        XCTAssertEqual(lib.photos.map(\.markState), [green, MarkState(label: nil, rating: 5, rejected: false), reject])
        lib.undo()
        XCTAssertEqual(lib.photos.map(\.markState), [.none, MarkState(label: nil, rating: 5, rejected: false), .none])
    }
}
