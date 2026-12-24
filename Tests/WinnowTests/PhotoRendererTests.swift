import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import Winnow

/// The embedded preview shown on iPhone and iPad, and copying as JPEGs of a chosen size.
final class PhotoRendererTests: TempDirTestCase {

    /// A real JPEG: red top left, green top right, blue bottom left, white bottom right.
    private func quadrants(_ w: Int, _ h: Int, orientation: Int? = nil) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let hw = CGFloat(w) / 2, hh = CGFloat(h) / 2
        for (x, y, c) in [(0, hh, [1, 0, 0]), (hw, hh, [0, 1, 0]), (0, 0, [0, 0, 1]), (hw, 0, [1, 1, 1])] as [(CGFloat, CGFloat, [CGFloat])] {
            ctx.setFillColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
            ctx.fill(CGRect(x: x, y: y, width: hw, height: hh))
        }
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func open(_ url: URL) throws -> CGImage {
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    /// Letters for the four corners, read top left, top right, bottom left, bottom right.
    private func corners(_ image: CGImage) -> String {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return [(w / 4, h / 4), (w * 3 / 4, h / 4), (w / 4, h * 3 / 4), (w * 3 / 4, h * 3 / 4)].map { x, y in
            let i = (y * w + x) * 4
            switch (px[i] > 128, px[i + 1] > 128, px[i + 2] > 128) {
            case (true, false, false): return "R"
            case (false, true, false): return "G"
            case (false, false, true): return "B"
            case (true, true, true): return "W"
            default: return "?"
            }
        }.joined()
    }

    private func rawPhoto(_ data: Data, name: String = "DSC00001.ARW", companions: [URL] = []) throws -> Photo {
        let url = dir.appendingPathComponent("card/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return Photo(id: 0, url: url, name: name, stem: (name as NSString).deletingPathExtension, fileSize: Int64(data.count),
                     modified: Date(timeIntervalSince1970: 1_700_000_000), isRAW: true, companions: companions)
    }

    private func run(_ photo: Photo, longEdge: Int?, to dest: URL) -> ExportJob {
        let job = ExportJob()
        var options = ExportJob.Options(); options.format = .jpeg(longEdge: longEdge)
        job.start(photos: [photo], to: dest, options: options)
        let deadline = Date().addingTimeInterval(20)
        while job.state == .running && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return job
    }

    // MARK: Embedded preview

    func testPreviewIsTurnedUprightForEveryOrientation() throws {
        let expected = [1: "RGBW", 2: "GRWB", 3: "WBGR", 4: "BWRG", 5: "RBGW", 6: "BRWG", 7: "WGBR", 8: "GWRB"]
        for (orientation, want) in expected {
            let raw = FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(orientation: orientation), exif: FakeRaw.cameraExif(), preview: quadrants(1200, 800))
            let p = try rawPhoto(raw, name: "O\(orientation).ARW")
            let image = try XCTUnwrap(PhotoRenderer.embeddedPreview(p.url, maxPixel: 600))
            XCTAssertEqual(corners(image), want, "orientation \(orientation)")
            XCTAssertEqual(image.width, orientation < 5 ? 600 : 400)
        }
    }

    /// The answers above, checked against Apple's own turning of a JPEG tagged with the same orientation.
    func testUprightAgreesWithImageIO() throws {
        for orientation in 1...8 {
            let url = dir.appendingPathComponent("\(orientation).jpg")
            try quadrants(300, 200, orientation: orientation).write(to: url)
            let apple = try XCTUnwrap(ImagePipeline.decode(url, maxPixel: 300, always: true))
            let ours = try XCTUnwrap(PhotoRenderer.upright(try open(url), orientation: orientation))
            XCTAssertEqual(corners(ours), corners(apple), "orientation \(orientation)")
        }
    }

    func testTheRawSaysWhichWayIsUpNotTheJpegInside() throws {
        let raw = FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(orientation: 6), exif: FakeRaw.cameraExif(), preview: quadrants(1200, 800, orientation: 6))
        let image = try XCTUnwrap(PhotoRenderer.embeddedPreview(try rawPhoto(raw).url, maxPixel: 600))
        XCTAssertEqual(corners(image), "BRWG", "turned once, not twice")
    }

    func testNoPreviewIsNilNotACrash() throws {
        XCTAssertNil(PhotoRenderer.embeddedPreview(try rawPhoto(FakeRaw.junk(5000)).url, maxPixel: 600))
        XCTAssertNil(PhotoRenderer.embeddedPreview(dir.appendingPathComponent("missing.ARW"), maxPixel: 600))
    }

    func testBlackBarsAreTrimmedButAnotherShapeIsRefused() throws {
        let padded = try open(try { let u = dir.appendingPathComponent("p.jpg"); try quadrants(1616, 1080).write(to: u); return u }())
        let trimmed = try XCTUnwrap(PhotoRenderer.matching(padded, size: CGSize(width: 6000, height: 4000)))
        XCTAssertEqual(trimmed.width, 1616); XCTAssertEqual(trimmed.height, 1077)
        XCTAssertNil(PhotoRenderer.matching(padded, size: CGSize(width: 6000, height: 3376)), "16:9")
    }

    // MARK: Copying as JPEGs

    func testCopiesAJpegOfTheChosenSizeWithItsLabelAndLeavesTheCardAlone() throws {
        let original = quadrants(1800, 1200, orientation: 6)
        var p = try rawPhoto(original, name: "DSC00001.JPG")
        p = Photo(id: 0, url: p.url, name: p.name, stem: p.stem, fileSize: p.fileSize, modified: p.modified, isRAW: false, companions: [])
        p.label = .green
        let dest = dir.appendingPathComponent("out")
        let job = run(p, longEdge: 900, to: dest)

        XCTAssertEqual(job.state, .finished); XCTAssertEqual(job.copied, 1); XCTAssertEqual(job.failures, [])
        XCTAssertFalse(job.allSafe, "a JPEG is not a backup of the original")
        let made = dest.appendingPathComponent("DSC00001.jpg")
        let image = try open(made)
        XCTAssertEqual([image.width, image.height], [600, 900])
        XCTAssertEqual(corners(image), "BRWG")
        XCTAssertEqual(corners(try XCTUnwrap(ImagePipeline.decode(made, maxPixel: 900, always: true))), "BRWG", "not turned a second time by its tag")
        XCTAssertEqual(XMPSidecar.read(dest.appendingPathComponent("DSC00001.xmp"))?.label, .green)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: made.path)[.modificationDate] as? Date, p.modified)
        XCTAssertEqual(try Data(contentsOf: p.url), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p.url.deletingLastPathComponent().path), ["DSC00001.JPG"])
    }

    func testNeverEnlarges() throws {
        let p = try rawPhoto(quadrants(600, 400), name: "A.JPG")
        for edge in [nil, 4096] as [Int?] {
            let made = try XCTUnwrap(PhotoRenderer.jpeg(of: Photo(id: 0, url: p.url, name: p.name, stem: p.stem, fileSize: 1, modified: p.modified,
                                                                  isRAW: false, companions: []), longEdge: edge))
            let src = try XCTUnwrap(CGImageSourceCreateWithData(made.data as CFData, nil))
            XCTAssertEqual(CGImageSourceCreateImageAtIndex(src, 0, nil)?.width, 600)
        }
    }

    func testRunningTwiceSkipsAndAnotherSizeGetsItsOwnName() throws {
        let p = try rawPhoto(FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(), exif: FakeRaw.cameraExif(), preview: quadrants(1500, 1000)))
        let dest = dir.appendingPathComponent("out")
        XCTAssertEqual(run(p, longEdge: 900, to: dest).copied, 1)
        XCTAssertEqual(run(p, longEdge: 900, to: dest).skipped, 1)
        XCTAssertEqual(run(p, longEdge: 600, to: dest).copied, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path).sorted(), ["DSC00001-1.jpg", "DSC00001.jpg"])
    }

    func testRefusesToWriteJpegsAmongTheOriginals() throws {
        let p = try rawPhoto(FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(), exif: FakeRaw.cameraExif(), preview: quadrants(1500, 1000)))
        let card = p.url.deletingLastPathComponent()
        let job = run(p, longEdge: 900, to: card)
        XCTAssertNotNil(job.stopReason); XCTAssertEqual(job.copied, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: card.path), ["DSC00001.ARW"])
    }

    func testRefusesAnotherChosenPhotosFolderToo() throws {
        let raw = FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(), exif: FakeRaw.cameraExif(), preview: quadrants(1500, 1000))
        let a = try rawPhoto(raw, name: "100/A.ARW"), b = try rawPhoto(raw, name: "101/B.ARW")
        let job = ExportJob()
        var options = ExportJob.Options(); options.format = .jpeg(longEdge: 900)
        let done = expectation(description: "done"); job.onFinish = { done.fulfill() }
        job.start(photos: [a, b], to: b.url.deletingLastPathComponent(), options: options)
        wait(for: [done], timeout: 20)
        XCTAssertNotNil(job.stopReason)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.url.deletingLastPathComponent().path), ["B.ARW"])
    }

    func testDevelopingWaitsWhileTheAppIsAway() {
        let front = Foreground(); front.set(false)
        let came = expectation(description: "came back")
        var visit = 0
        DispatchQueue.global().async { visit = front.waitUntilInFront(); came.fulfill() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { front.set(true) }
        wait(for: [came], timeout: 5)
        XCTAssertEqual(visit, 1)
    }

    func testFullSizeMeansNoLimit() {
        XCTAssertEqual(ExportJob.JPEGSize.format(0), .jpeg(longEdge: nil))
        XCTAssertEqual(ExportJob.JPEGSize.format(3000), .jpeg(longEdge: 3000))
        XCTAssertTrue(ExportJob.JPEGSize.edges.contains(ExportJob.JPEGSize.usual))
    }

    func testUsesTheCamerasOwnJpegAndDoesNotCopyItToo() throws {
        let pair = dir.appendingPathComponent("card/DSC00001.JPG")
        let raw = FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(), exif: FakeRaw.cameraExif(), preview: FakeRaw.jpeg(width: 1616, height: 1080))
        let p = try rawPhoto(raw, companions: [pair])
        try quadrants(3000, 2000).write(to: pair)
        let dest = dir.appendingPathComponent("out")
        XCTAssertEqual(run(p, longEdge: 2048, to: dest).copied, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), ["DSC00001.jpg"])
        XCTAssertEqual(try open(dest.appendingPathComponent("DSC00001.jpg")).width, 2048)
    }

    func testAnUnreadablePhotoIsReportedAndLeavesNothingBehind() throws {
        let dest = dir.appendingPathComponent("out")
        let job = run(try rawPhoto(FakeRaw.junk(5000)), longEdge: 900, to: dest)
        XCTAssertEqual(job.failures.count, 1); XCTAssertEqual(job.copied, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [])
    }

    /// Opt in: WINNOW_TEST_RAW_DIR=/folder/of/raws. Times both ways to a preview, and develops one RAW to a JPEG.
    func testRealRawFilesAtSeveralSizes() throws {
        guard let path = ProcessInfo.processInfo.environment["WINNOW_TEST_RAW_DIR"] else { throw XCTSkip("no RAW folder given") }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil).filter { FileKinds.isRAW($0.pathExtension) }
        var ours = 0.0, apples = 0.0
        for url in files {
            var t = Date(); XCTAssertNotNil(PhotoRenderer.embeddedPreview(url, maxPixel: 480), url.lastPathComponent); ours += Date().timeIntervalSince(t)
            t = Date(); _ = ImagePipeline.decode(url, maxPixel: 480, always: false); apples += Date().timeIntervalSince(t)
        }
        print("per file: own reader \(ours / Double(files.count) * 1000) ms, ImageIO \(apples / Double(files.count) * 1000) ms")
        let url = try XCTUnwrap(files.first)
        // Core Image develops on iOS; it must agree with ImageIO, which does on the Mac.
        let ci = try XCTUnwrap(PhotoRenderer.develop(url, maxPixel: 2000)), io = try XCTUnwrap(ImagePipeline.decode(url, maxPixel: 2000, always: true))
        XCTAssertEqual(ci.width, io.width, accuracy: 4); XCTAssertEqual(ci.height, io.height, accuracy: 4)
        for edge in [1080, 2048, nil] as [Int?] {
            let t = Date()
            let made = try XCTUnwrap(PhotoRenderer.jpeg(of: Photo(id: 0, url: url, name: "", stem: "", fileSize: 0, modified: Date(), isRAW: true, companions: []), longEdge: edge))
            let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(made.data as CFData, nil)!, 0, nil) as! [String: Any]
            print(edge as Any, props["PixelWidth"]!, props["PixelHeight"]!, made.data.count, made.isSmaller, Date().timeIntervalSince(t))
            XCTAssertNotNil((props["{Exif}"] as? [String: Any])?["ExposureTime"])
        }
    }

    /// A JPG called DSC00001 beside another shoot's DSC00001.ARW would write its marks into that photo's file.
    func testAnotherPhotosMarksAndNameAreLeftAlone() throws {
        let dest = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        try Data("another photo".utf8).write(to: dest.appendingPathComponent("dsc00001.ARW"))
        try XMPSidecar.write(to: dest.appendingPathComponent("dsc00001.xmp"), label: .red, rating: 5, rejected: false)
        let marks = try Data(contentsOf: dest.appendingPathComponent("dsc00001.xmp"))
        var p = try rawPhoto(FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(), exif: FakeRaw.cameraExif(), preview: quadrants(1500, 1000)))
        p.label = .green
        XCTAssertEqual(run(p, longEdge: 900, to: dest).copied, 1)
        XCTAssertEqual(run(p, longEdge: 900, to: dest).skipped, 1, "found again under its new name")
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("dsc00001.xmp")), marks)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path).sorted(),
                       ["DSC00001-1.jpg", "DSC00001-1.xmp", "dsc00001.ARW", "dsc00001.xmp"])
    }
}
