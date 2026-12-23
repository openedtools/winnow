import XCTest
@testable import Winnow

final class CameraCatalogTests: TempDirTestCase {
    private let base = URL(string: "http://192.168.122.1:64321/upnp/control/ContentDirectory")!

    private func soap(_ items: String, returned: String = "1", total: String = "1") -> Data {
        let didl = "<DIDL-Lite xmlns:dc=\"d\" xmlns:upnp=\"u\">\(items)</DIDL-Lite>"
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return Data("<s:Envelope xmlns:s=\"s\"><s:Body><Result>\(didl)</Result><NumberReturned>\(returned)</NumberReturned><TotalMatches>\(total)</TotalMatches></s:Body></s:Envelope>".utf8)
    }

    private func shot(_ id: String, date: Double = 0, size: Int64? = nil) -> CameraPhoto {
        CameraPhoto(id: id, title: "\(id).JPG", date: Date(timeIntervalSince1970: date), dateText: nil,
                    original: .init(url: base, size: size, mime: "image/jpeg"), preview: nil, thumbnail: nil)
    }

    private func page(_ photos: [CameraPhoto], folders: [String] = [], total: Int) -> CameraPage {
        var p = CameraPage()
        p.photos = photos; p.folders = folders; p.returned = photos.count + folders.count; p.total = total
        return p
    }

    // MARK: Reading an answer

    func testAPhotoWithItsSizes() throws {
        let item = """
        <item id="1"><dc:title>A&amp;B.JPG</dc:title><upnp:class>object.item.imageItem.photo</upnp:class><dc:date>2026-12-19T10:01:00</dc:date>\
        <res protocolInfo="http-get:*:image/jpeg:DLNA.ORG_PN=JPEG_TN">/t.jpg</res>\
        <res protocolInfo="http-get:*:image/jpeg:DLNA.ORG_PN=JPEG_LRG">/l.jpg</res>\
        <res protocolInfo="http-get:*:image/jpeg:*" size="123">/o.jpg</res></item>
        """
        let photo = try XCTUnwrap(CameraPage.parse(soap(item), base: base)?.photos.first)
        XCTAssertEqual(photo.title, "A&B.JPG")
        XCTAssertEqual(photo.original?.size, 123)
        XCTAssertEqual(photo.original?.url.absoluteString, "http://192.168.122.1:64321/o.jpg")
        XCTAssertEqual(photo.preview?.url.lastPathComponent, "l.jpg")
        XCTAssertEqual(photo.thumbnail?.lastPathComponent, "t.jpg")
        XCTAssertFalse(photo.isPreviewOnly)
        XCTAssertEqual(Calendar.current.component(.hour, from: try XCTUnwrap(photo.date)), 10, "camera time is local time")
    }

    func testARawHasOnlyItsPreviewAndMoviesAreLeftOut() throws {
        let items = """
        <item id="1"><dc:title>R.ARW</dc:title><upnp:class>object.item.imageItem</upnp:class><res protocolInfo="http-get:*:image/jpeg:DLNA.ORG_PN=JPEG_LRG">/l.jpg</res></item>\
        <item id="2"><dc:title>M.MP4</dc:title><upnp:class>object.item.videoItem</upnp:class><res protocolInfo="http-get:*:video/mp4:*">/m.mp4</res></item>
        """
        let page = try XCTUnwrap(CameraPage.parse(soap(items, returned: "2", total: "2"), base: base))
        XCTAssertEqual(page.photos.map(\.title), ["R.ARW"])
        XCTAssertTrue(page.photos[0].isPreviewOnly)
        XCTAssertEqual(page.returned, 2, "the movie still counts towards the next page")
    }

    func testMissingCountsAndBrokenAnswers() {
        XCTAssertEqual(CameraPage.parse(soap("<container id=\"d\"/>", returned: "", total: ""), base: base)?.returned, 1)
        XCTAssertNil(CameraPage.parse(Data("<html>busy".utf8), base: base))
        XCTAssertEqual(CameraPage.parse(Data("<a><Result></Result></a>".utf8), base: base)?.photos.count, 0)
    }

    // MARK: Listing

    func testEveryPageOfEveryFolderNewestFirst() async throws {
        let list = try await CameraListing.read(roots: ["PushRoot", "PhotoRoot"]) { id, start in
            switch (id, start) {
            case ("PushRoot", _): return self.page([], total: 0)
            case ("PhotoRoot", _): return self.page([], folders: ["d1", "d2"], total: 2)
            case ("d1", 0): return self.page([self.shot("a", date: 1)], total: 2)
            case ("d1", _): return self.page([self.shot("b", date: 2)], total: 2)
            default: return self.page([self.shot("c", date: 3)], total: 1)
            }
        }
        XCTAssertEqual(list.photos.map(\.id), ["c", "b", "a"])
        XCTAssertTrue(list.complete)
    }

    func testAnUnknownTotalStillReadsEveryPage() async throws {
        let list = try await CameraListing.read(roots: ["r"]) { _, start in
            self.page(start < 3 ? [self.shot("p\(start)")] : [], total: 0)
        }
        XCTAssertEqual(list.photos.count, 3)
    }

    func testACameraThatRepeatsItselfEnds() async throws {
        var asked = 0
        let list = try await CameraListing.read(roots: ["r"]) { _, _ in
            asked += 1
            return self.page([self.shot("same")], folders: ["r"], total: 0)
        }
        XCTAssertEqual(list.photos.count, 1)
        XCTAssertEqual(asked, 2)
    }

    func testOneUnreadableFolderCostsOnlyThatFolder() async throws {
        struct Bad: Error {}
        let list = try await CameraListing.read(roots: ["r"]) { id, _ in
            if id == "r" { return self.page([], folders: ["bad", "good"], total: 2) }
            if id == "bad" { throw Bad() }
            return self.page([self.shot("a")], total: 1)
        }
        XCTAssertEqual(list.photos.map(\.id), ["a"])
        XCTAssertFalse(list.complete)
    }

    func testWiFiLostPartwayKeepsWhatCameAndSaysSo() async throws {
        let list = try await CameraListing.read(roots: ["r"]) { _, start in
            if start > 0 { throw URLError(.networkConnectionLost) }
            return self.page([self.shot("a")], total: 5)
        }
        XCTAssertEqual(list.photos.count, 1)
        XCTAssertFalse(list.complete)
    }

    func testNoAnswerAtAllIsAnErrorNotAnEmptyCamera() async {
        do {
            _ = try await CameraListing.read(roots: ["r"]) { _, _ in throw URLError(.timedOut) }
            XCTFail("should throw")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
    }

    func testCancelledIsNeverAShortList() async {
        do {
            _ = try await CameraListing.read(roots: ["r"]) { _, start in
                if start > 0 { throw CancellationError() }
                return self.page([self.shot("a")], total: 5)
            }
            XCTFail("should throw")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    // MARK: Picks

    func testPicksSurviveAListThatWasCutShort() {
        var picks = CameraPicks()
        XCTAssertEqual(picks.carry(["a", "b"], into: ["a"], complete: false), ["a"])
        XCTAssertEqual(picks.carry(["a"], into: ["a", "b", "c"], complete: true), ["a", "b"], "b comes back picked")
    }

    func testAPhotoGoneFromAFullListIsForgotten() {
        var picks = CameraPicks()
        XCTAssertEqual(picks.carry(["a"], into: ["b"], complete: true), [])
        XCTAssertEqual(picks.carry([], into: ["a", "b"], complete: true), [])
    }

    func testAPickTakenBackMeanwhileStaysOff() {
        var picks = CameraPicks()
        _ = picks.carry(["a", "b"], into: ["a"], complete: false)
        XCTAssertEqual(picks.carry([], into: ["a", "b"], complete: true), ["b"])
    }

    // MARK: Files

    func testSpaceCountsOnlyWhatIsNotHereYet() throws {
        _ = try touch("a.JPG", bytes: 10)
        let photos = [shot("a", size: 10), shot("b", size: 500), shot("c")].map { ($0, $0.original!) }
        XCTAssertNil(CameraFiles.spaceShort(for: photos, in: dir, free: 600, spare: 100))
        XCTAssertEqual(CameraFiles.spaceShort(for: photos, in: dir, free: 550, spare: 100), 50)
        XCTAssertNil(CameraFiles.spaceShort(for: photos, in: dir, free: nil), "unknown space never blocks")
        XCTAssertNil(CameraFiles.spaceShort(for: [photos[0]], in: dir, free: 0, spare: 100), "nothing new to fetch")
    }

    func testDownloadsNeverOverwriteAndSkipWhatIsHere() throws {
        _ = try touch("a.JPG", bytes: 10)
        let same = shot("a", size: 10), other = shot("a", size: 20)
        XCTAssertEqual(CameraFiles.target(for: same, same.original!, in: dir).0.lastPathComponent, "a.JPG")
        XCTAssertFalse(CameraFiles.target(for: same, same.original!, in: dir).isNew)
        let next = CameraFiles.target(for: other, other.original!, in: dir)
        XCTAssertEqual(next.0.lastPathComponent, "a 2.JPG")
        XCTAssertTrue(next.isNew)
    }

    func testANameFromTheCameraCannotLeaveTheFolder() {
        let photo = CameraPhoto(id: "x", title: "../../evil.JPG", date: nil, dateText: nil,
                                original: .init(url: base, size: 1, mime: "image/jpeg"), preview: nil, thumbnail: nil)
        XCTAssertEqual(CameraFiles.target(for: photo, photo.original!, in: dir).0.deletingLastPathComponent().path, dir.path)
        let dots = CameraPhoto(id: "x", title: "..", date: nil, dateText: nil,
                               original: .init(url: base, size: 1, mime: "image/jpeg"), preview: nil, thumbnail: nil)
        XCTAssertEqual(CameraFiles.target(for: dots, dots.original!, in: dir).0.standardizedFileURL.deletingLastPathComponent().path, dir.standardizedFileURL.path)
    }
}
