import XCTest
import ImageIO
@testable import Winnow

final class SchedulerTests: XCTestCase {

    /// Newest-first within a priority is what makes scrolling feel instant.
    func testHigherPriorityThenNewestRunsFirst() {
        let scheduler = Scheduler(maxConcurrent: 1)
        let gate = DispatchSemaphore(value: 0)
        let done = expectation(description: "all jobs ran")
        var order: [String] = []
        let lock = NSLock()
        func record(_ s: String) { lock.lock(); order.append(s); lock.unlock() }

        scheduler.submit(key: "blocker", priority: 0) { gate.wait() }      // occupies the only worker
        Thread.sleep(forTimeInterval: 0.1)
        scheduler.submit(key: "oldLow", priority: 0) { record("oldLow") }
        scheduler.submit(key: "newLow", priority: 0) { record("newLow") }
        scheduler.submit(key: "high", priority: 10) { record("high"); done.fulfill() }
        gate.signal()

        wait(for: [done], timeout: 5)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(order, ["high", "newLow", "oldLow"])
    }

    func testDecodeWorkersFollowTheCoresWithinLimits() {
        XCTAssertEqual(ImagePipeline.decodeWorkers(cores: 2), 4)
        XCTAssertEqual(ImagePipeline.decodeWorkers(cores: 10), 10)
        XCTAssertEqual(ImagePipeline.decodeWorkers(cores: 24), 12)
    }

    /// A cached thumbnail carries its RAW's capture time and size, so reopening a folder doesn't parse every RAW again.
    func testCachedThumbnailCarriesCaptureTimeAndSize() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meta-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let ctx = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
        let meta = PhotoMeta(captured: nil, size: CGSize(width: 6000, height: 4000))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyExifDictionary: ImagePipeline.metaProperties(meta, captured: "2023:04:01 10:22:13")] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let back = try XCTUnwrap(ImagePipeline.storedMeta(CGImageSourceCreateWithURL(url as CFURL, nil)!))
        XCTAssertEqual(back.size, CGSize(width: 6000, height: 4000))
        XCTAssertEqual(back.captured, ExifReader.parseDate("2023:04:01 10:22:13"))
        XCTAssertNotNil(back.captured)
    }

    /// Two cards both hold /DCIM/100MSDCF/DSC00001.ARW. Memory caches must not hand the second card the first card's
    /// thumbnail or capture time.
    func testSamePathOnAnotherCardIsADifferentPhoto() {
        let url = URL(fileURLWithPath: "/Volumes/Untitled/DCIM/100MSDCF/DSC00001.ARW")
        let cardA = Photo(id: 0, url: url, name: "DSC00001.ARW", stem: "DSC00001", fileSize: 25_000_000,
                          modified: Date(timeIntervalSince1970: 1_700_000_000), isRAW: true, companions: [], sidecar: nil)
        let cardB = Photo(id: 0, url: url, name: "DSC00001.ARW", stem: "DSC00001", fileSize: 25_000_000,
                          modified: Date(timeIntervalSince1970: 1_700_090_000), isRAW: true, companions: [], sidecar: nil)
        XCTAssertNotEqual(ImagePipeline.memoryKey(cardA), ImagePipeline.memoryKey(cardB))
        XCTAssertEqual(ImagePipeline.memoryKey(cardA), ImagePipeline.memoryKey(cardA))
    }

    /// exiftool -P fixing a camera clock keeps size and modified time; the change time still moves, so the cached
    /// thumbnail (and the capture time stored in it) is not reused.
    func testAMetadataEditThatKeepsTheModifiedTimeGetsANewCacheFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("edit-\(UUID().uuidString).ARW")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(count: 64).write(to: url)
        let photo = Photo(id: 0, url: url, name: url.lastPathComponent, stem: "edit", fileSize: 64,
                          modified: Date(timeIntervalSince1970: 1_700_000_000), isRAW: true, companions: [], sidecar: nil)
        let before = ImagePipeline.diskName(for: photo)
        XCTAssertEqual(ImagePipeline.diskName(for: photo), before)
        Thread.sleep(forTimeInterval: 1.1)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)   // changes ctime only
        XCTAssertNotEqual(ImagePipeline.diskName(for: photo), before)
    }

    func testJobKeysGiveBackThePathEvenWithBarsInIt() {
        XCTAssertEqual(ImagePipeline.path(fromJobKey: "p|/Volumes/A|B/x.ARW|1234|1700000000"), "/Volumes/A|B/x.ARW")
    }

    /// A reset clock writes "0000:00:00 00:00:00" to DateTimeOriginal; the date that sorted the photo (the TIFF
    /// DateTime) is the one stored, so it sorts the same once cached.
    func testTheStoredCaptureTimeIsTheOneThatParsed() {
        let props: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifDateTimeOriginal as String: "0000:00:00 00:00:00"],
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFDateTime as String: "2023:04:01 10:22:13"],
        ]
        XCTAssertEqual(ExifReader.capturedString(props), "2023:04:01 10:22:13")
        XCTAssertEqual(ExifReader.parseDate(ExifReader.capturedString(props)), ExifReader.meta(from: props).captured)
    }

    func testOldCacheFileWithoutMarkerIsNotTrusted() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("old-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let ctx = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertNil(ImagePipeline.storedMeta(CGImageSourceCreateWithURL(url as CFURL, nil)!))
    }

    func testBumpRaisesAWaitingJob() {
        let scheduler = Scheduler(maxConcurrent: 1)
        let gate = DispatchSemaphore(value: 0)
        let done = expectation(description: "ran")
        var order: [String] = []
        let lock = NSLock()

        scheduler.submit(key: "blocker", priority: 0) { gate.wait() }
        Thread.sleep(forTimeInterval: 0.1)
        scheduler.submit(key: "a", priority: 0) { lock.lock(); order.append("a"); lock.unlock() }
        scheduler.submit(key: "b", priority: 0) { lock.lock(); order.append("b"); lock.unlock(); done.fulfill() }
        scheduler.bump(key: "a", priority: 50)
        gate.signal()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(order, ["a", "b"])
    }

    func testDuplicateKeysRunOnce() {
        let scheduler = Scheduler(maxConcurrent: 1)
        let gate = DispatchSemaphore(value: 0)
        let counter = Counter()
        scheduler.submit(key: "blocker", priority: 0) { gate.wait() }
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(scheduler.submit(key: "x", priority: 0) { counter.increment() })
        XCTAssertFalse(scheduler.submit(key: "x", priority: 5) { counter.increment() })
        gate.signal()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(counter.value, 1)
    }

    func testCancelRemovesQueuedJobs() {
        let scheduler = Scheduler(maxConcurrent: 1)
        let gate = DispatchSemaphore(value: 0)
        let counter = Counter()
        scheduler.submit(key: "blocker", priority: 0) { gate.wait() }
        Thread.sleep(forTimeInterval: 0.1)
        scheduler.submit(key: "p|a", priority: 0) { counter.increment() }
        scheduler.submit(key: "t|b", priority: 0) { counter.increment() }
        let removed = scheduler.cancel { $0.hasPrefix("p|") }
        XCTAssertEqual(removed, ["p|a"])
        gate.signal()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(counter.value, 1)
    }

    private final class Counter {
        private let lock = NSLock(); private var n = 0
        func increment() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
}

final class ExporterTests: TempDirTestCase {

    private func run(_ photos: [Photo], to dest: URL, options: ExportJob.Options = .init()) -> ExportJob {
        let job = ExportJob()
        job.start(photos: photos, to: dest, options: options)
        let deadline = Date().addingTimeInterval(10)
        while job.state == .running && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return job
    }

    private func makePhoto(_ name: String, bytes: Int, label: ColorLabel? = nil, rating: Int = 0, companions: [URL] = []) throws -> Photo {
        let url = try touch(name, bytes: bytes, in: dir.appendingPathComponent("src"))
        var p = Photo(id: 0, url: url, name: name, stem: url.deletingPathExtension().lastPathComponent,
                      fileSize: Int64(bytes), modified: Date(), isRAW: true, companions: companions)
        p.label = label; p.rating = rating
        return p
    }

    func testCopiesOriginalsAndLeavesThemUntouched() throws {
        let a = try makePhoto("A.ARW", bytes: 1000), b = try makePhoto("B.ARW", bytes: 2000)
        let dest = dir.appendingPathComponent("out")
        let job = run([a, b], to: dest)

        XCTAssertEqual(job.state, .finished)
        XCTAssertEqual(job.copied, 2)
        XCTAssertTrue(job.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("A.ARW")), try Data(contentsOf: a.url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.url.path), "originals are never moved")
    }

    func testCarriesPairedJpegAndStampsLabelIntoSidecar() throws {
        let jpg = try touch("src/A.JPG", bytes: 50)
        let a = try makePhoto("A.ARW", bytes: 1000, label: .red, rating: 3, companions: [jpg])
        let dest = dir.appendingPathComponent("out")
        _ = run([a], to: dest)

        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("A.JPG").path))
        let values = XMPSidecar.read(dest.appendingPathComponent("A.xmp"))
        XCTAssertEqual(values?.label, .red)
        XCTAssertEqual(values?.rating, 3)
    }

    func testCanLeaveSidecarsAndPairsBehind() throws {
        let jpg = try touch("src/A.JPG", bytes: 50)
        let a = try makePhoto("A.ARW", bytes: 1000, label: .red, companions: [jpg])
        let dest = dir.appendingPathComponent("out")
        var options = ExportJob.Options(); options.includeSidecars = false; options.includeCompanions = false; options.embedMarks = false
        _ = run([a], to: dest, options: options)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), ["A.ARW"])
    }

    func testRunningTwiceSkipsFilesAlreadyThere() throws {
        let a = try makePhoto("A.ARW", bytes: 1000)
        let dest = dir.appendingPathComponent("out")
        _ = run([a], to: dest)
        let second = run([a], to: dest)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), ["A.ARW"], "no duplicate A-1.ARW")
        XCTAssertEqual(second.failures.count, 0)
    }

    func testDifferentFileWithSameNameIsKeptNotOverwritten() throws {
        let a = try makePhoto("A.ARW", bytes: 1000)
        let dest = dir.appendingPathComponent("out")
        _ = try touch("out/A.ARW", bytes: 7)          // someone else's A.ARW
        _ = run([a], to: dest)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("A.ARW")).count, 7, "existing file untouched")
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("A-1.ARW")).count, 1000)
    }
}
