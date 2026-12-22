import XCTest
import Foundation
@testable import Winnow

final class JpegScannerTests: XCTestCase {
    func testMeasuresABaselineJpegThroughStuffingAndRestartMarkers() {
        let jpeg = FakeRaw.jpeg(width: 1616, height: 1080)
        let (status, info) = jpeg.withUnsafeBytes { JpegScanner.probe($0, start: 0) }
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(info?.width, 1616)
        XCTAssertEqual(info?.height, 1080)
        XCTAssertEqual(info?.end, jpeg.count)
    }

    func testRejectsLosslessJpegBlocksThatHoldCompressedRawData() {
        let jpeg = FakeRaw.jpeg(width: 6000, height: 4000, lossless: true)
        let (status, _) = jpeg.withUnsafeBytes { JpegScanner.probe($0, start: 0) }
        XCTAssertEqual(status, .invalid)
    }

    func testReportsTruncationWhenTheStreamRunsOffTheWindow() {
        let jpeg = FakeRaw.jpeg(width: 100, height: 100, entropyPadding: 500)
        let cut = jpeg.prefix(jpeg.count - 40)
        let (status, _) = cut.withUnsafeBytes { JpegScanner.probe($0, start: 0) }
        XCTAssertEqual(status, .truncated)
    }

    func testScanFindsEveryJpegAndSkipsThumbnailsNestedInsideOne() {
        let thumb = FakeRaw.jpeg(width: 160, height: 120)
        let exif = FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(), thumbnail: thumb)
        let big = FakeRaw.jpeg(width: 4000, height: 3000, exifTiff: exif)
        let file = FakeRaw.concat(FakeRaw.junk(300), FakeRaw.jpeg(width: 200, height: 100), FakeRaw.junk(50), big, FakeRaw.junk(80))
        let (found, truncated) = file.withUnsafeBytes { JpegScanner.scan($0) }
        XCTAssertFalse(truncated)
        XCTAssertEqual(found.map { Int($0.area) }, [200 * 100, 4000 * 3000])   // the nested 160x120 is not listed
    }

    func testScanFindsAJpegRightAfterAStrayStart() {
        let file = FakeRaw.concat(Data([0xFF, 0xD8]), FakeRaw.jpeg(width: 200, height: 100))
        let (found, _) = file.withUnsafeBytes { JpegScanner.scan($0) }
        XCTAssertEqual(found.map { Int($0.width) }, [200])
    }

    func testFindsTheExifBlockOfAJpeg() {
        let tiff = FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(make: "NIKON CORPORATION", model: "NIKON Z 6"))
        let jpeg = FakeRaw.jpeg(width: 100, height: 100, exifTiff: tiff)
        let range = jpeg.withUnsafeBytes { JpegScanner.findExif($0) }
        XCTAssertNotNil(range)
        XCTAssertEqual(jpeg[range!.lowerBound], UInt8(ascii: "I"))
    }
}

final class RawPreviewTests: TempDirTestCase {
    private func writeFile(_ name: String, _ bytes: Data) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    func testPicksTheLargestJpegAdvertisedByTheTiffStructure() throws {
        let preview = FakeRaw.jpeg(width: 1616, height: 1080, entropyPadding: 400)
        let raw = FakeRaw.tiff(
            ifd0: FakeRaw.cameraIfd0(orientation: 6),
            exif: FakeRaw.cameraExif(),
            preview: preview,
            thumbnail: FakeRaw.jpeg(width: 160, height: 120),
            trailing: FakeRaw.junk(20_000)
        )
        let result = try XCTUnwrap(RawPreview.extract(try writeFile("A.ARW", raw)))

        XCTAssertEqual(result.width, 1616)
        XCTAssertEqual(result.height, 1080)
        XCTAssertEqual(result.orientation, 6)                          // from the RAW's IFD0, not the JPEG
        XCTAssertEqual(result.jpeg, preview)
    }

    func testIgnoresLosslessJpegRawDataEvenWhenItIsHuge() throws {
        let preview = FakeRaw.jpeg(width: 1616, height: 1080)
        let rawData = FakeRaw.concat(FakeRaw.junk(100), FakeRaw.jpeg(width: 6000, height: 4000, lossless: true), FakeRaw.junk(100))
        let raw = FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(), exif: FakeRaw.cameraExif(), preview: preview, trailing: rawData)
        let result = try XCTUnwrap(RawPreview.extract(try writeFile("B.CR2", raw)))
        XCTAssertEqual(result.width, 1616)
        XCTAssertEqual(result.height, 1080)
    }

    func testScansForJpegsWhenTheContainerIsUnfamiliar() throws {
        let big = FakeRaw.jpeg(width: 3000, height: 2000, entropyPadding: 300)
        let file = FakeRaw.concat(FakeRaw.junk(4000), FakeRaw.jpeg(width: 160, height: 120), FakeRaw.junk(900), big, FakeRaw.junk(2000))
        let result = try XCTUnwrap(RawPreview.extract(try writeFile("C.RW2", file)))
        XCTAssertEqual(result.width, 3000)
        XCTAssertEqual(result.height, 2000)
        XCTAssertEqual(result.jpeg, big)
        XCTAssertEqual(result.orientation, 1)
    }

    func testReadsWhichWayIsUpFromACanonCR3() throws {
        let file = FakeRaw.cr3File(cmt1: FakeRaw.tiff(ifd0: FakeRaw.cameraIfd0(make: "Canon", orientation: 8)),
                                   cmt2: FakeRaw.tiff(ifd0: FakeRaw.cameraExif()), previewJpeg: FakeRaw.jpeg(width: 1620, height: 1080))
        let url = dir.appendingPathComponent("IMG_0001.CR3")
        try file.write(to: url)
        let preview = try XCTUnwrap(RawPreview.extract(url))
        XCTAssertEqual(preview.orientation, 8)
        XCTAssertEqual(preview.width, 1620)
    }

    /// Two files made of nothing but false starts, one of them hiding each start inside the last one's segment.
    func testAFileFullOfFalseStartsIsGivenUpOnQuickly() throws {
        for pattern in [[0xFF, 0xD8], [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04]] as [[UInt8]] {
            let url = dir.appendingPathComponent("BAD.ARW")
            try Data((0..<(2_000_000 / pattern.count)).flatMap { _ in pattern }).write(to: url)
            let start = Date()
            XCTAssertNil(RawPreview.extract(url))
            XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        }
    }

    func testFindsAPreviewThatSitsBeyondTheFirstMegabyte() throws {
        let big = FakeRaw.jpeg(width: 2400, height: 1600, entropyPadding: 1000)
        let file = FakeRaw.concat(FakeRaw.junk(2_000_000), big, FakeRaw.junk(500_000))
        let result = try XCTUnwrap(RawPreview.extract(try writeFile("D.ORF", file)))
        XCTAssertEqual(result.width, 2400)
        XCTAssertEqual(result.height, 1600)
        XCTAssertEqual(result.jpeg, big)
    }

    func testReturnsNothingWhenOnlyLosslessDataExists() throws {
        let file = FakeRaw.concat(FakeRaw.junk(100), FakeRaw.jpeg(width: 6000, height: 4000, lossless: true))
        XCTAssertNil(RawPreview.extract(try writeFile("E.DNG", file)))
    }

    /// Opt-in: point WINNOW_TEST_RAW_DIR at a folder of real RAW files to check the extractor against actual cameras.
    func testRealRawFilesYieldAFullSizePreview() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["WINNOW_TEST_RAW_DIR"],
              !dirPath.isEmpty else { return }
        let folder = URL(fileURLWithPath: dirPath, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { return }

        let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let files = entries.filter { FileKinds.isRAW($0.pathExtension) }.prefix(40)
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let preview = try XCTUnwrap(RawPreview.extract(file), "no preview in \(file.lastPathComponent)")
            XCTAssertGreaterThanOrEqual(max(preview.width, preview.height), 1000,
                                        "\(file.lastPathComponent) preview is only \(preview.width)x\(preview.height)")
            XCTAssertGreaterThanOrEqual(preview.jpeg.count, 4)
            XCTAssertEqual(preview.jpeg[0], 0xFF)
            XCTAssertEqual(preview.jpeg[1], 0xD8)
            XCTAssertEqual(preview.jpeg[preview.jpeg.count - 2], 0xFF)
            XCTAssertEqual(preview.jpeg[preview.jpeg.count - 1], 0xD9)
        }
    }
}

// MARK: - FakeRaw

/// Byte-level fixtures: tiny fake JPEGs (structurally valid, not decodable) and a little-endian TIFF writer.
enum FakeRaw {
    private static func appendBE16(_ data: inout Data, _ v: Int) {
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func writeLE16(_ data: inout Data, at offset: Int, _ v: UInt16) {
        data[offset] = UInt8(v & 0xFF)
        data[offset + 1] = UInt8((v >> 8) & 0xFF)
    }

    private static func writeLE32(_ data: inout Data, at offset: Int, _ v: UInt32) {
        data[offset] = UInt8(v & 0xFF)
        data[offset + 1] = UInt8((v >> 8) & 0xFF)
        data[offset + 2] = UInt8((v >> 16) & 0xFF)
        data[offset + 3] = UInt8((v >> 24) & 0xFF)
    }

    private static func writeBE32(_ data: inout Data, at offset: Int, _ v: UInt32) {
        data[offset] = UInt8((v >> 24) & 0xFF)
        data[offset + 1] = UInt8((v >> 16) & 0xFF)
        data[offset + 2] = UInt8((v >> 8) & 0xFF)
        data[offset + 3] = UInt8(v & 0xFF)
    }

    /// A JPEG that is structurally valid for Winnow's marker walker: SOI, optional EXIF APP1, JFIF, SOF, SOS,
    /// entropy data with byte stuffing and a restart marker, EOI.
    static func jpeg(width: Int, height: Int, lossless: Bool = false, exifTiff: Data? = nil, entropyPadding: Int = 0) -> Data {
        var d = Data([0xFF, 0xD8])
        if let exifTiff {
            let payload = Data("Exif\0\0".utf8) + exifTiff
            d.append(contentsOf: [0xFF, 0xE1])
            appendBE16(&d, payload.count + 2)
            d.append(payload)
        }
        d.append(contentsOf: [0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0])
        d.append(contentsOf: [0xFF, lossless ? 0xC3 : 0xC0, 0x00, 0x11, 0x08])
        appendBE16(&d, height)
        appendBE16(&d, width)
        d.append(contentsOf: [0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01])
        d.append(contentsOf: [0xFF, 0xDA, 0x00, 0x0C, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11, 0x00, 0x3F, 0x00])
        d.append(contentsOf: [0x12, 0x34, 0xFF, 0x00, 0x56, 0xFF, 0xD0, 0x78, 0x9A])
        if entropyPadding > 0 {
            d.append(Data(repeating: 0x55, count: entropyPadding))
        }
        d.append(contentsOf: [0xFF, 0xD9])
        return d
    }

    static func junk(_ count: Int, value: UInt8 = 0x37) -> Data {
        Data(repeating: value, count: count)
    }

    /// A Fujifilm RAF: 160-byte header whose fields at 84/88 give the embedded JPEG's offset and length.
    static func rafFile(_ jpeg: Data) -> Data {
        var header = Data(count: 160)
        let magic = Data("FUJIFILMCCD-RAW 0201FF129503".utf8)
        header.replaceSubrange(0..<magic.count, with: magic)
        writeBE32(&header, at: 84, 160)
        writeBE32(&header, at: 88, UInt32(jpeg.count))
        return concat(header, jpeg, junk(3000))
    }

    private static func box(_ name: String, _ payload: Data) -> Data {
        var out = Data(count: 8 + payload.count)
        writeBE32(&out, at: 0, UInt32(out.count))
        let nameBytes = Data(name.utf8)
        out.replaceSubrange(4..<(4 + nameBytes.count), with: nameBytes)
        out.replaceSubrange(8..<out.count, with: payload)
        return out
    }

    /// A Canon CR3 skeleton: ftyp, CMT1 (IFD0 TIFF), CMT2 (EXIF IFD TIFF), PRVW (preview JPEG), mdat.
    static func cr3File(cmt1: Data, cmt2: Data, previewJpeg: Data) -> Data {
        concat(
            box("ftyp", concat(Data("crx ".utf8), Data(count: 4), Data("crx isom".utf8))),
            box("CMT1", cmt1),
            box("CMT2", cmt2),
            box("PRVW", concat(Data(count: 8), previewJpeg)),
            box("mdat", junk(4000))
        )
    }

    static func concat(_ parts: Data...) -> Data {
        var out = Data()
        out.reserveCapacity(parts.reduce(0) { $0 + $1.count })
        for part in parts { out.append(part) }
        return out
    }

    // MARK: TIFF writer (little-endian)

    struct Entry {
        let tag: UInt16
        let type: UInt16
        let count: UInt32
        let data: Data

        static func short(_ tag: UInt16, _ values: UInt16...) -> Entry {
            var d = Data(count: values.count * 2)
            for (i, v) in values.enumerated() { writeLE16(&d, at: i * 2, v) }
            return Entry(tag: tag, type: 3, count: UInt32(values.count), data: d)
        }

        static func long(_ tag: UInt16, _ values: UInt32...) -> Entry {
            var d = Data(count: values.count * 4)
            for (i, v) in values.enumerated() { writeLE32(&d, at: i * 4, v) }
            return Entry(tag: tag, type: 4, count: UInt32(values.count), data: d)
        }

        static func ascii(_ tag: UInt16, _ text: String) -> Entry {
            let d = Data((text + "\0").utf8)
            return Entry(tag: tag, type: 2, count: UInt32(d.count), data: d)
        }

        static func rational(_ tag: UInt16, _ numerator: UInt32, _ denominator: UInt32) -> Entry {
            var d = Data(count: 8)
            writeLE32(&d, at: 0, numerator)
            writeLE32(&d, at: 4, denominator)
            return Entry(tag: tag, type: 5, count: 1, data: d)
        }

        static func srational(_ tag: UInt16, _ numerator: Int32, _ denominator: Int32) -> Entry {
            var d = Data(count: 8)
            writeLE32(&d, at: 0, UInt32(bitPattern: numerator))
            writeLE32(&d, at: 4, UInt32(bitPattern: denominator))
            return Entry(tag: tag, type: 10, count: 1, data: d)
        }
    }

    /// Lays out: header, IFD0 (+ExifIFD pointer, + preview pointer), ExifIFD, IFD1 (thumbnail), out-of-line values,
    /// preview JPEG, thumbnail JPEG, then `trailing` (stand-in for the raw sensor data).
    static func tiff(ifd0: [Entry], exif: [Entry]? = nil, preview: Data? = nil, thumbnail: Data? = nil, trailing: Data? = nil) -> Data {
        var e0 = ifd0
        var ex = exif ?? []
        var e1: [Entry] = []

        if !ex.isEmpty { e0.append(.long(0x8769, 0)) }
        if let preview {
            e0.append(.long(0x0201, 0))
            e0.append(.long(0x0202, UInt32(preview.count)))
        }
        if let thumbnail {
            e1.append(.short(0x0103, 6))
            e1.append(.long(0x0201, 0))
            e1.append(.long(0x0202, UInt32(thumbnail.count)))
        }

        e0.sort { $0.tag < $1.tag }
        ex.sort { $0.tag < $1.tag }
        e1.sort { $0.tag < $1.tag }

        func ifdSize(_ list: [Entry]) -> Int { list.isEmpty ? 0 : 2 + 12 * list.count + 4 }
        let ifd0Off = 8
        let exifOff = ifd0Off + ifdSize(e0)
        let ifd1Off = exifOff + ifdSize(ex)
        let blobStart = ifd1Off + ifdSize(e1)

        var blobOffsets: [Int: Int] = [:]
        var cursor = blobStart
        let allEntries = e0 + ex + e1
        for (idx, e) in allEntries.enumerated() where e.data.count > 4 {
            blobOffsets[idx] = cursor
            cursor += e.data.count + (e.data.count & 1)
        }
        let previewOff = cursor; cursor += preview?.count ?? 0
        let thumbOff = cursor; cursor += thumbnail?.count ?? 0
        let total = cursor + (trailing?.count ?? 0)

        var file = Data(count: total)
        file[0] = UInt8(ascii: "I")
        file[1] = UInt8(ascii: "I")
        file[2] = 42
        file[3] = 0
        writeLE32(&file, at: 4, UInt32(ifd0Off))

        func writeIfd(at: Int, entries: [Entry], baseIndex: Int, isIfd0: Bool, next: Int) {
            guard !entries.isEmpty else { return }
            writeLE16(&file, at: at, UInt16(entries.count))
            for (i, e) in entries.enumerated() {
                let p = at + 2 + i * 12
                writeLE16(&file, at: p, e.tag)
                writeLE16(&file, at: p + 2, e.type)
                writeLE32(&file, at: p + 4, e.count)

                var valueData = e.data
                if e.tag == 0x8769 && isIfd0 {
                    var patched = Data(count: 4)
                    writeLE32(&patched, at: 0, UInt32(exifOff))
                    valueData = patched
                } else if e.tag == 0x0201 {
                    var patched = Data(count: 4)
                    writeLE32(&patched, at: 0, UInt32(isIfd0 ? previewOff : thumbOff))
                    valueData = patched
                }

                if valueData.count <= 4 {
                    file.replaceSubrange((p + 8)..<(p + 8 + valueData.count), with: valueData)
                } else if let off = blobOffsets[baseIndex + i] {
                    writeLE32(&file, at: p + 8, UInt32(off))
                    file.replaceSubrange(off..<(off + valueData.count), with: valueData)
                }
            }
            writeLE32(&file, at: at + 2 + entries.count * 12, UInt32(next))
        }

        writeIfd(at: ifd0Off, entries: e0, baseIndex: 0, isIfd0: true, next: e1.isEmpty ? 0 : ifd1Off)
        writeIfd(at: exifOff, entries: ex, baseIndex: e0.count, isIfd0: false, next: 0)
        writeIfd(at: ifd1Off, entries: e1, baseIndex: e0.count + ex.count, isIfd0: false, next: 0)
        if let preview {
            file.replaceSubrange(previewOff..<(previewOff + preview.count), with: preview)
        }
        if let thumbnail {
            file.replaceSubrange(thumbOff..<(thumbOff + thumbnail.count), with: thumbnail)
        }
        if let trailing {
            file.replaceSubrange(cursor..<(cursor + trailing.count), with: trailing)
        }
        return file
    }

    /// The IFD0 entries every camera RAW has.
    static func cameraIfd0(make: String = "SONY", model: String = "ILCE-7M2", orientation: Int = 1, date: String = "2026:10:11 05:51:25") -> [Entry] {
        [
            .ascii(0x010F, make),
            .ascii(0x0110, model),
            .short(0x0112, UInt16(orientation)),
            .ascii(0x0132, date),
        ]
    }

    static func cameraExif(width: Int = 6000, height: Int = 4000) -> [Entry] {
        [
            .rational(0x829A, 1, 250),          // 1/250 s
            .rational(0x829D, 28, 10),          // f/2.8
            .short(0x8827, 400),                // ISO 400
            .ascii(0x9003, "2026:10:11 05:51:25"),
            .srational(0x9204, -7, 10),         // -0.7 EV
            .rational(0x920A, 500, 10),         // 50 mm
            .long(0xA002, UInt32(width)),
            .long(0xA003, UInt32(height)),
            .ascii(0xA434, "FE 50mm F1.8"),
        ]
    }
}
