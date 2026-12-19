import XCTest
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

    func testRandomizedOrderMatchesReferenceModel() {
        struct SeededRNG {
            private var state: UInt64 = 0x123456789ABCDEF0
            mutating func nextInt(upperBound: Int) -> Int {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Int((state >> 33) % UInt64(upperBound))
            }
        }

        let scheduler = Scheduler(maxConcurrent: 1)
        let gate = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var order: [String] = []
        var ref: [String: (priority: Int, seq: Int)] = [:]
        var refSeq = 0
        var rng = SeededRNG()

        scheduler.submit(key: "blocker", priority: 0) { gate.wait() }
        Thread.sleep(forTimeInterval: 0.1)

        let keySpace = 40
        for _ in 0..<400 {
            let op = rng.nextInt(upperBound: 10)
            let key = "k\(rng.nextInt(upperBound: keySpace))"
            let priority = rng.nextInt(upperBound: 20)

            if op < 5 {
                let added = scheduler.submit(key: key, priority: priority) {
                    lock.lock()
                    order.append(key)
                    lock.unlock()
                }
                if let existing = ref[key] {
                    XCTAssertFalse(added)
                    if priority > existing.priority {
                        ref[key] = (priority, existing.seq)
                    }
                } else {
                    XCTAssertTrue(added)
                    refSeq += 1
                    ref[key] = (priority, refSeq)
                }
            } else if op < 8 {
                scheduler.bump(key: key, priority: priority)
                if let existing = ref[key], priority > existing.priority {
                    ref[key] = (priority, existing.seq)
                }
            } else {
                let targetKey = key
                let removed = Set(scheduler.cancel { $0 == targetKey })
                let expectedRemoved: Set<String> = ref.removeValue(forKey: targetKey) != nil ? [targetKey] : []
                XCTAssertEqual(removed, expectedRemoved)
            }
        }

        let expected = ref.sorted {
            if $0.value.priority != $1.value.priority { return $0.value.priority > $1.value.priority }
            return $0.value.seq > $1.value.seq
        }.map(\.key)

        gate.signal()

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            lock.lock()
            let count = order.count
            lock.unlock()
            if count >= expected.count { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        Thread.sleep(forTimeInterval: 0.05)

        lock.lock()
        let actual = order
        lock.unlock()
        XCTAssertEqual(actual, expected)
    }

    func testBumpManyTimesAndCancelRunsNothing() {
        let scheduler = Scheduler(maxConcurrent: 1)
        let gate = DispatchSemaphore(value: 0)
        let done = expectation(description: "other job ran")
        let lock = NSLock()
        var order: [String] = []

        scheduler.submit(key: "blocker", priority: 0) { gate.wait() }
        Thread.sleep(forTimeInterval: 0.1)
        scheduler.submit(key: "bumped", priority: 0) {
            lock.lock(); order.append("bumped"); lock.unlock()
        }
        for p in 1...50 {
            scheduler.bump(key: "bumped", priority: p)
        }
        scheduler.submit(key: "other", priority: 5) {
            lock.lock(); order.append("other"); lock.unlock()
            done.fulfill()
        }
        let removed = scheduler.cancel { $0 == "bumped" }
        XCTAssertEqual(removed, ["bumped"])
        gate.signal()

        wait(for: [done], timeout: 5)
        Thread.sleep(forTimeInterval: 0.1)
        lock.lock()
        let actual = order
        lock.unlock()
        XCTAssertEqual(actual, ["other"])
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
