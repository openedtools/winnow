import Foundation

/// Pulls the full-size JPEG preview out of a RAW file without decoding the RAW itself.
/// Every modern RAW carries one; reading it is what makes culling instant (milliseconds per frame
/// instead of a full RAW development).
///
/// Strategy: (1) follow the file's own structure — TIFF IFDs for ARW/CR2/NEF/DNG/ORF/RW2/PEF, the header
/// for Fujifilm RAF — which touches only the first megabyte; (2) if that finds nothing big enough,
/// scan for JPEG streams (this is how CR3 and unusual layouts are handled). The largest decodable
/// JPEG wins; lossless-JPEG raw data is rejected.
enum RawPreview {
    /// An embedded JPEG pulled out of a RAW file.
    struct Preview {
        /// The JPEG bytes, ready for any decoder.
        let jpeg: Data
        /// EXIF orientation of the photo (1–8); the JPEG's own pixels are not rotated.
        let orientation: Int
        /// Pixel width as stored.
        let width: Int
        /// Pixel height as stored.
        let height: Int
    }

    private static let firstWindow = 1 << 20
    private static let scanWindow = 8 << 20
    private static let wholeFileLimit: Int64 = 512 << 20
    private static let maxHintLength: Int64 = 64 << 20
    private static let enoughPixels = 1000              // long edge at which a structural hit is good enough

    private struct Candidate {
        let bytes: Data
        let width: Int
        let height: Int

        var area: Int64 { Int64(width) * Int64(height) }
    }

    /// Blocking and safe from any thread; keeps no global state.
    static func extract(_ url: URL) -> Preview? {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            let endOffset = try handle.seekToEnd()
            guard endOffset <= UInt64(Int64.max) else { return nil }
            let fileLength = Int64(endOffset)

            try handle.seek(toOffset: 0)
            guard let head = try handle.read(upToCount: firstWindow), head.count >= 16 else { return nil }

            let tiffOrientation = TiffReader(bytes: head)?.readOrientation()

            var best = structural(handle: handle, head: head, fileLength: fileLength)
            if best == nil || max(best!.width, best!.height) < enoughPixels {
                if let scanned = scan(handle: handle, url: url, head: head, fileLength: fileLength),
                   best == nil || scanned.area > best!.area {
                    best = scanned
                }
            }
            guard let chosen = best else { return nil }

            let orientation = tiffOrientation ?? cr3Orientation(head) ?? exifOrientation(inJpeg: chosen.bytes) ?? 1
            return Preview(jpeg: chosen.bytes, orientation: orientation, width: chosen.width, height: chosen.height)
        } catch {
            return nil
        }
    }

    // MARK: Structural lookup

    private static func structural(handle: FileHandle, head: Data, fileLength: Int64) -> Candidate? {
        var hints: [(offset: Int64, length: Int64)] = []

        if let tiff = TiffReader(bytes: head) {
            collectTiffHints(tiff, into: &hints)
        } else if isRaf(head) {
            if let off = readUInt32BE(head, at: 84), let len = readUInt32BE(head, at: 88) {
                hints.append((Int64(off), Int64(len)))
            }
        }

        var best: Candidate?
        for (offset, length) in hints {
            guard length >= 100, length <= maxHintLength,
                  offset >= 0, offset <= fileLength - length else { continue }
            guard let bytes = readRange(handle: handle, head: head, offset: offset, length: Int(length)),
                  bytes.count >= 4,
                  bytes[bytes.startIndex] == 0xFF,
                  bytes[bytes.startIndex + 1] == 0xD8 else { continue }

            let probed = bytes.withUnsafeBytes { buf in
                JpegScanner.probe(buf, start: 0)
            }
            guard probed.0 == .ok, let info = probed.1 else { continue }

            let exact: Data
            if info.end == bytes.count {
                exact = bytes
            } else {
                let s = bytes.startIndex
                exact = Data(bytes[s..<(s + info.end)])
            }
            let candidate = Candidate(bytes: exact, width: info.width, height: info.height)
            if best == nil || candidate.area > best!.area {
                best = candidate
            }
        }
        return best
    }

    private static func isRaf(_ data: Data) -> Bool {
        let magic: [UInt8] = Array("FUJIFILMCCD-RAW".utf8)
        guard data.count >= 100 else { return false }
        let s = data.startIndex
        for i in 0..<magic.count {
            if data[s + i] != magic[i] { return false }
        }
        return true
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, data.count - offset >= 4 else { return nil }
        let s = data.startIndex + offset
        return (UInt32(data[s]) << 24)
             | (UInt32(data[s + 1]) << 16)
             | (UInt32(data[s + 2]) << 8)
             |  UInt32(data[s + 3])
    }

    /// JPEG locations a TIFF container advertises: JPEGInterchangeFormat pairs (0x0201/0x0202),
    /// JPEG-compressed strips (compression 6/7), and Panasonic's JpgFromRaw (0x002E).
    private static func collectTiffHints(_ t: TiffReader, into hints: inout [(offset: Int64, length: Int64)]) {
        var seen = Set<UInt32>()

        func walk(_ startOffset: UInt32, depth: Int) {
            var offset = startOffset
            while offset != 0, seen.count < 24, seen.insert(offset).inserted {
                guard let (entries, next) = t.readIfd(offset) else { return }

                var jpegOffset: UInt32?
                var jpegLength: UInt32?
                var stripOffset: UInt32?
                var stripLength: UInt32?
                var compression: UInt32 = 0

                for e in entries {
                    switch e.tag {
                    case 0x0103:
                        compression = t.uint(e) ?? 0
                    case 0x0111:
                        stripOffset = t.uint(e)
                    case 0x0117:
                        stripLength = t.uint(e)
                    case 0x0201:
                        jpegOffset = t.uint(e)
                    case 0x0202:
                        jpegLength = t.uint(e)
                    case 0x002E where e.rel >= 0:
                        hints.append((e.rel, Int64(e.count)))
                    case 0x014A where depth < 2:
                        let limit = min(Int(e.count), 8)
                        for i in 0..<limit {
                            if let sub = t.uint(e, index: i) {
                                walk(sub, depth: depth + 1)
                            }
                        }
                    default:
                        break
                    }
                }

                if let jo = jpegOffset, let jl = jpegLength, jl > 0 {
                    hints.append((Int64(jo), Int64(jl)))
                }
                if (compression == 6 || compression == 7), let so = stripOffset, let sl = stripLength, sl > 0 {
                    hints.append((Int64(so), Int64(sl)))
                }
                offset = next
            }
        }

        walk(t.firstIfd, depth: 0)
    }

    private static func readRange(handle: FileHandle, head: Data, offset: Int64, length: Int) -> Data? {
        guard offset >= 0, length >= 0 else { return nil }
        let length64 = Int64(length)
        if offset <= Int64(head.count) - length64 {
            let s = head.startIndex + Int(offset)
            return Data(head[s..<(s + length)])
        }

        do {
            try handle.seek(toOffset: UInt64(offset))
            var result = Data()
            result.reserveCapacity(length)
            while result.count < length {
                let remaining = length - result.count
                guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else {
                    return nil
                }
                result.append(chunk)
            }
            return result
        } catch {
            return nil
        }
    }

    // MARK: Scan

    private static func scan(handle: FileHandle, url: URL, head: Data, fileLength: Int64) -> Candidate? {
        func run(_ data: Data) -> (candidate: Candidate?, truncated: Bool) {
            let (found, truncated) = data.withUnsafeBytes { buf in
                JpegScanner.scan(buf)
            }
            guard let top = found.max(by: { $0.area < $1.area }) else {
                return (nil, truncated)
            }
            let s = data.startIndex
            let bytes = Data(data[(s + top.start)..<(s + top.end)])
            return (Candidate(bytes: bytes, width: top.width, height: top.height), truncated)
        }

        if fileLength <= Int64(firstWindow) {
            return run(head).candidate
        }

        var best: Candidate?
        var truncated = false
        if let window = readRange(handle: handle, head: head, offset: 0, length: Int(min(fileLength, Int64(scanWindow)))) {
            let result = run(window)
            best = result.candidate
            truncated = result.truncated
        }

        if (best == nil || truncated), fileLength > Int64(scanWindow), fileLength <= wholeFileLimit {
            if let mapped = try? Data(contentsOf: url, options: .mappedIfSafe) {
                let all = run(mapped).candidate
                if let all, best == nil || all.area > best!.area {
                    best = all
                }
            }
        }
        return best
    }

    /// Canon CR3 is not TIFF: it keeps the photo's own tags in a box named CMT1, itself a small TIFF.
    private static func cr3Orientation(_ head: Data) -> Int? {
        let name = Data("CMT1".utf8)
        var from = head.startIndex
        while let hit = head.range(of: name, in: from..<head.endIndex) {
            let start = hit.upperBound - head.startIndex
            if let size = readUInt32BE(head, at: start - 8), size >= 16,
               let found = TiffReader(bytes: head, start: start, end: min(start - 8 + Int(size), head.count))?.readOrientation() {
                return found
            }
            from = hit.upperBound
        }
        return nil
    }

    /// Reads tag 0x0112 from a JPEG's own EXIF APP1 block when the outer container isn't TIFF.
    private static func exifOrientation(inJpeg jpeg: Data) -> Int? {
        let range = jpeg.withUnsafeBytes { buf in
            JpegScanner.findExif(buf)
        }
        guard let range else { return nil }
        return TiffReader(bytes: jpeg, start: range.lowerBound, end: range.upperBound)?.readOrientation()
    }
}

// MARK: - JpegScanner

/// Finds and measures JPEG streams inside other files (the preview every RAW carries).
/// Pure byte-walking — no decoder involved — so it's fast and works the same on every platform.
enum JpegScanner {
    struct Info: Equatable {
        let start: Int
        let end: Int
        let width: Int
        let height: Int

        var length: Int { end - start }
        var area: Int64 { Int64(width) * Int64(height) }
    }

    enum Status: Equatable {
        case ok
        case invalid
        case truncated
    }

    /// Walks the JPEG that starts at `start` (an FF D8) marker by marker until its EOI.
    /// Only baseline / extended / progressive Huffman JPEGs count: the lossless-JPEG (SOF3...) blocks that hold
    /// compressed RAW data on Canon and DNG files are rejected, as are arithmetic-coded streams.
    static func probe(_ b: UnsafeRawBufferPointer, start: Int) -> (Status, Info?) {
        var reached = start
        return probe(b, start: start, reached: &reached)
    }

    /// `reached` is how far the walk got, so `scan` can tell when a file is wasting its time.
    private static func probe(_ b: UnsafeRawBufferPointer, start: Int, reached: inout Int) -> (Status, Info?) {
        guard start >= 0, b.count - start >= 2 else { return (.truncated, nil) }
        guard b[start] == 0xFF, b[start + 1] == 0xD8 else { return (.invalid, nil) }

        var p = start + 2
        defer { reached = p }
        var width = 0
        var height = 0
        var sawSof = false
        var sawSos = false

        while true {
            guard b.count - p >= 2 else { return (.truncated, nil) }
            guard b[p] == 0xFF else { return (.invalid, nil) }
            while p + 1 < b.count && b[p + 1] == 0xFF { p += 1 }       // fill bytes
            guard b.count - p >= 2 else { return (.truncated, nil) }
            let m = b[p + 1]
            p += 2

            if m == 0xD9 {                                              // EOI
                guard sawSos, width > 0, height > 0 else { return (.invalid, nil) }
                return (.ok, Info(start: start, end: p, width: width, height: height))
            }
            if m == 0xD8 { return (.invalid, nil) }                    // another JPEG starts: this one never ended
            if m == 0x00 || m == 0x01 || (0xD0...0xD7).contains(m) { continue }   // standalone markers

            guard b.count - p >= 2 else { return (.truncated, nil) }
            let len = (Int(b[p]) << 8) | Int(b[p + 1])
            guard len >= 2 else { return (.invalid, nil) }
            guard b.count - p >= len else { return (.truncated, nil) }

            if m == 0xC0 || m == 0xC1 || m == 0xC2 {
                guard len >= 8 else { return (.invalid, nil) }
                height = (Int(b[p + 3]) << 8) | Int(b[p + 4])
                width = (Int(b[p + 5]) << 8) | Int(b[p + 6])
                sawSof = true
            } else if m == 0xC3 || m == 0xC5 || m == 0xC6 || m == 0xC7
                || m == 0xC9 || m == 0xCA || m == 0xCB
                || m == 0xCD || m == 0xCE || m == 0xCF {
                return (.invalid, nil)
            }
            p += len

            if m == 0xDA {                                              // SOS: entropy-coded data follows
                guard sawSof else { return (.invalid, nil) }
                sawSos = true
                guard let base = b.baseAddress else { return (.truncated, nil) }
                while true {
                    guard p < b.count else { return (.truncated, nil) }
                    guard let hit = memchr(base.advanced(by: p), 0xFF, b.count - p) else {
                        return (.truncated, nil)
                    }
                    p = base.distance(to: UnsafeRawPointer(hit))
                    guard b.count - p >= 2 else { return (.truncated, nil) }
                    let n = b[p + 1]
                    if n == 0x00 || (0xD0...0xD7).contains(n) { p += 2; continue }   // stuffed byte / restart
                    if n == 0xFF { p += 1; continue }                                 // fill
                    break                                                              // a real marker
                }
            }
        }
    }

    /// Every complete, decodable JPEG in `b`. Streams nested inside an accepted one
    /// (EXIF thumbnails) are skipped. `truncated` is set when a stream ran off the end of the window.
    static func scan(_ b: UnsafeRawBufferPointer) -> (found: [Info], truncated: Bool) {
        var truncated = false
        var found: [Info] = []
        guard let base = b.baseAddress else { return (found, false) }

        var pos = 0
        // A damaged or hostile file can hold millions of false starts that each lead to the end. Real files stay far
        // below this limit, and giving up only means no quick preview.
        var budget = b.count * 16
        while b.count - pos >= 3, budget > 0 {
            guard let hit = memchr(base.advanced(by: pos), 0xFF, b.count - pos) else { break }
            let s = base.distance(to: UnsafeRawPointer(hit))
            guard b.count - s >= 3 else { break }
            guard b[s + 1] == 0xD8, b[s + 2] == 0xFF else {
                pos = s + 1
                continue
            }

            var reached = s
            let (status, info) = probe(b, start: s, reached: &reached)
            budget -= reached - s
            if status == .ok, let info {
                found.append(info)
                pos = info.end
            } else {
                if status == .truncated { truncated = true }
                pos = s + 2            // not 3: in FF D8 FF D8 FF the next start begins at this one's last byte
            }
        }
        return (found, truncated)
    }

    /// Locates the EXIF TIFF block of a JPEG (APP1 "Exif\0\0"). Returns buffer indices `start..<end`.
    static func findExif(_ b: UnsafeRawBufferPointer, soi: Int = 0) -> Range<Int>? {
        guard soi >= 0, b.count - soi >= 4, b[soi] == 0xFF, b[soi + 1] == 0xD8 else { return nil }
        var p = soi + 2
        while b.count - p >= 4 {
            guard b[p] == 0xFF else { return nil }
            let m = b[p + 1]
            if m == 0xFF { p += 1; continue }
            if m == 0xD8 || m == 0x01 || (0xD0...0xD7).contains(m) { p += 2; continue }
            if m == 0xDA || m == 0xD9 { return nil }
            let len = (Int(b[p + 2]) << 8) | Int(b[p + 3])
            guard len >= 2 else { return nil }
            if m == 0xE1, len >= 8, b.count - p >= 10,
               b[p + 4] == 0x45, b[p + 5] == 0x78, b[p + 6] == 0x69, b[p + 7] == 0x66,   // "Exif"
               b[p + 8] == 0, b[p + 9] == 0 {
                let end = min(p + 2 + len, b.count)
                return (p + 10)..<end
            }
            p += 2 + len
        }
        return nil
    }
}

// MARK: - TiffReader

/// Minimal TIFF/EXIF structure reader over an in-memory window of a file.
/// Garbage never crashes: every offset is bounds-checked using 64-bit `Int` arithmetic.
struct TiffReader {
    struct Entry {
        let tag: UInt16
        let type: UInt16
        let count: UInt32
        /// Absolute buffer index of the value bytes, or -1 when they lie outside the window.
        let pos: Int
        /// Offset relative to the TIFF header for out-of-line values (even if outside the window); -1 for inline values.
        let rel: Int64
    }

    private let buf: Data
    private let base: Int

    /// Index (relative to the start of the buffer) where the TIFF header ("II" / "MM") starts.
    let start: Int
    /// Exclusive upper bound of valid bytes (relative to the start of the buffer).
    let end: Int
    let little: Bool

    init?(bytes: Data, start: Int = 0, end: Int? = nil) {
        let limit = min(end ?? bytes.count, bytes.count)
        guard start >= 0, start <= limit, limit - start >= 8 else { return nil }
        let s = bytes.startIndex + start
        let isLittle = bytes[s] == 0x49 && bytes[s + 1] == 0x49   // "II"
        let isBig = bytes[s] == 0x4D && bytes[s + 1] == 0x4D      // "MM"
        guard isLittle || isBig else { return nil }
        self.buf = bytes
        self.base = bytes.startIndex
        self.start = start
        self.end = limit
        self.little = isLittle
    }

    init?(bytes: [UInt8], start: Int = 0, end: Int? = nil) {
        self.init(bytes: Data(bytes), start: start, end: end)
    }

    var firstIfd: UInt32 { u32(start + 4) ?? 0 }

    func u16(_ pos: Int) -> UInt16? {
        guard pos >= start, end - pos >= 2 else { return nil }
        let p = base + pos
        let a = UInt16(buf[p])
        let b = UInt16(buf[p + 1])
        return little ? (a | (b << 8)) : ((a << 8) | b)
    }

    func u32(_ pos: Int) -> UInt32? {
        guard pos >= start, end - pos >= 4 else { return nil }
        let p = base + pos
        let a = UInt32(buf[p])
        let b = UInt32(buf[p + 1])
        let c = UInt32(buf[p + 2])
        let d = UInt32(buf[p + 3])
        return little
            ? (a | (b << 8) | (c << 16) | (d << 24))
            : ((a << 24) | (b << 16) | (c << 8) | d)
    }

    private static func typeSize(_ type: UInt16) -> Int {
        switch type {
        case 1, 2, 6, 7: return 1
        case 3, 8: return 2
        case 4, 9, 11, 13: return 4
        case 5, 10, 12, 16, 17, 18: return 8
        default: return 1
        }
    }

    /// Entries of the IFD at `offset` (relative to the TIFF header), or `nil` if it isn't readable.
    func readIfd(_ offset: UInt32) -> (entries: [Entry], next: UInt32)? {
        let off = Int(offset)
        guard off >= 8, end - start - 2 >= off else { return nil }
        let abs = start + off
        guard let countRaw = u16(abs) else { return nil }
        let n = Int(countRaw)
        guard n > 0, n <= 512, end - (abs + 2) >= n * 12 else { return nil }

        var list: [Entry] = []
        list.reserveCapacity(n)
        for i in 0..<n {
            let e = abs + 2 + i * 12
            guard let tag = u16(e), let type = u16(e + 2), let count = u32(e + 4) else { return nil }
            let size = Self.typeSize(type).multipliedReportingOverflow(by: Int(count))
            guard !size.overflow else { return nil }
            let byteCount = size.partialValue
            if byteCount <= 4 {
                list.append(Entry(tag: tag, type: type, count: count, pos: e + 8, rel: -1))
            } else {
                guard let relU = u32(e + 8) else { return nil }
                let rel = Int(relU)
                let inWindow = rel <= end - start && byteCount <= (end - start) - rel
                list.append(Entry(tag: tag, type: type, count: count, pos: inWindow ? start + rel : -1, rel: Int64(relU)))
            }
        }

        var next: UInt32 = 0
        let nextPos = abs + 2 + n * 12
        if end - nextPos >= 4, let value = u32(nextPos) {
            next = value
        }
        return (list, next)
    }

    func uint(_ e: Entry, index: Int = 0) -> UInt32? {
        guard e.pos >= start, index >= 0, Int64(index) < Int64(e.count) else { return nil }
        switch e.type {
        case 3:
            let step = index.multipliedReportingOverflow(by: 2)
            guard !step.overflow, end - e.pos - 2 >= step.partialValue else { return nil }
            return u16(e.pos + step.partialValue).map(UInt32.init)
        case 4, 13:
            let step = index.multipliedReportingOverflow(by: 4)
            guard !step.overflow, end - e.pos - 4 >= step.partialValue else { return nil }
            return u32(e.pos + step.partialValue)
        case 1, 7:
            guard end - e.pos > index else { return nil }
            return UInt32(buf[base + e.pos + index])
        default:
            return nil
        }
    }

    /// Reads EXIF orientation (tag 0x0112) from the TIFF's first IFD if it's a valid value (1–8).
    func readOrientation() -> Int? {
        guard let (entries, _) = readIfd(firstIfd) else { return nil }
        for e in entries where e.tag == 0x0112 {
            if let v = uint(e), (1...8).contains(v) {
                return Int(v)
            }
            return nil
        }
        return nil
    }
}
