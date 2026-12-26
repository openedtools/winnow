import Foundation
import Observation

/// Where one photo's files were copied to: the RAW first, then its JPG.
struct CopyReceipt {
    struct File { let original: URL; let copy: URL }
    let photo: Photo
    let files: [File]
}

/// Copies the keepers somewhere else. Always a copy — originals are never moved or deleted.
/// On APFS, same-volume copies are instant clones; across volumes they stream normally.
///
/// Each file is written under a hidden temporary name and renamed into place only after its size checks out,
/// so a copy cut short (card pulled, disk full, Mac asleep, app quit) never leaves a broken file under a real
/// photo's name. When the card or the destination goes away, or the destination fills up, the job stops at once
/// with one plain reason instead of failing every remaining photo one by one.
@Observable
final class ExportJob {
    enum State: Equatable { case idle, running, finished, cancelled }

    var state: State = .idle
    var done = 0
    var total = 0
    /// Photos whose files were written by this job.
    var copied = 0
    /// Photos already in the destination from an earlier copy (same name, size and date), left as they were.
    var skipped = 0
    var failures: [String] = []
    /// JPEGs that came out smaller than asked, because this device can't develop that camera's RAW files.
    var smaller = 0
    /// Set when the whole job had to stop early, e.g. "The card was removed." Photos after that point were not tried.
    var stopReason: String?
    /// Which file each copied photo landed in, originals only. What `CardCleaner.deleteCopied` checks against.
    private(set) var receipts: [CopyReceipt] = []
    var currentName = ""
    var destination: URL?
    /// Called on the main queue when the job ends (finished or cancelled).
    @ObservationIgnored var onFinish: (() -> Void)?

    @ObservationIgnored private var cancelFlag = false

    var progress: Double { total == 0 ? 0 : Double(done) / Double(total) }

    /// Every photo is safely in the destination: copied now or already there. Nothing failed, nothing stopped.
    var allSafe: Bool { state == .finished && stopReason == nil && failures.isEmpty && copied + skipped == total && !madeJPEGs }
    /// This job made JPEGs, not copies of the originals, so the originals are not backed up by it.
    private(set) var madeJPEGs = false

    struct Options {
        var includeSidecars = true
        var includeCompanions = true
        /// Also stamp the label/rating into an XMP sidecar next to each copy.
        var embedMarks = true
        var format = Format.originals
    }

    /// What lands in the destination: the files as shot, or a JPEG of each photo.
    enum Format: Equatable {
        case originals
        /// `longEdge` in pixels; nil for the photo's own size. The paired JPEG stays behind: it would be a second
        /// picture of the same photo under the same name.
        case jpeg(longEdge: Int?)
    }

    /// The JPEG sizes the apps offer, and what each is good for. 0 is the photo's own size.
    enum JPEGSize {
        static let edges = [1080, 2048, 3000, 4096, 0]
        static let usual = 2048

        static func title(_ edge: Int) -> String { edge == 0 ? "Full" : String(edge) }

        static func detail(_ edge: Int) -> String {
            switch edge {
            case 0: return "As large as each photo is. Every RAW is developed, so this is the slowest."
            case 1080: return "1080 pixels on the long side. Quick to make and small to send."
            case 2048: return "2048 pixels on the long side. Good for messages and posting."
            case 3000: return "3000 pixels on the long side. Good for small prints."
            default: return "\(edge) pixels on the long side. Sharp on a 4K screen."
            }
        }

        static func format(_ edge: Int) -> Format { .jpeg(longEdge: edge == 0 ? nil : edge) }
    }

    func cancel() { cancelFlag = true }

    func start(photos: [Photo], to destination: URL, options: Options) {
        self.destination = destination
        state = .running
        done = 0; copied = 0; skipped = 0; smaller = 0; failures = []; stopReason = nil; receipts = []
        total = photos.count
        madeJPEGs = options.format != .originals
        cancelFlag = false

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let fm = FileManager.default
            do { try fm.createDirectory(at: destination, withIntermediateDirectories: true) } catch {
                DispatchQueue.main.async {
                    self.failures.append("Can't create \(destination.lastPathComponent): \(error.localizedDescription)")
                    self.state = .finished
                    self.onFinish?()
                }
                return
            }
            Self.removeLeftoverPartials(in: destination)

            var stop: String?
            // New JPEGs never go among the originals, not even beside another chosen photo's: next to a RAW of the same
            // name, one would look like the camera's own.
            if options.format != .originals,
               Set(photos.map { $0.url.deletingLastPathComponent() }).contains(where: { Self.sameFile($0, destination) }) {
                stop = "“\(Self.folderName(destination))” is where the originals already are. Choose a different folder."
            }
            for photo in photos {
                if cancelFlag || stop != nil { break }
                DispatchQueue.main.async { self.currentName = photo.name }

                var sources = [photo.url]
                if options.includeCompanions, options.format == .originals { sources += photo.companions }
                var newPrimary: URL?
                var primarySkipped = false
                var ok = true
                var landed: [CopyReceipt.File] = []
                for (i, src) in sources.enumerated() {
                    let result: CopyResult
                    switch options.format {
                    case .originals: result = Self.copy(src, into: destination)
                    // Each photo's pixels are let go before the next one is opened: a phone can't hold two or three.
                    case .jpeg(let edge): result = autoreleasepool {
                        Self.makeJPEG(of: photo, longEdge: edge, into: destination) { DispatchQueue.main.async { self.smaller += 1 } }
                    }
                    }
                    switch result {
                    case .copied(let url): landed.append(.init(original: src, copy: url)); if i == 0 { newPrimary = url }
                    case .skipped(let url): landed.append(.init(original: src, copy: url)); if i == 0 { newPrimary = url; primarySkipped = true }
                    case .failed(let message): ok = false; DispatchQueue.main.async { self.failures.append("\(src.lastPathComponent): \(message)") }
                    case .stop(let reason): ok = false; stop = reason
                    }
                    if stop != nil { break }
                }
                if stop != nil { break }

                if options.includeSidecars, ok, let primary = newPrimary {
                    // Written whole (temporary name, then rename) like the photos, and a failure is reported: a
                    // missing sidecar means missing labels on the copy, so the cleanup offer is held back too.
                    let sidecarDest = XMPSidecar.url(for: primary)
                    let existing = photo.sidecar ?? XMPSidecar.url(for: photo.url)
                    do {
                        if fm.fileExists(atPath: existing.path), !fm.fileExists(atPath: sidecarDest.path) {
                            try Data(contentsOf: existing).write(to: sidecarDest, options: .atomic)
                        }
                        if options.embedMarks, photo.label != nil || photo.rating > 0 || photo.rejected {
                            try XMPSidecar.write(to: sidecarDest, label: photo.label, rating: photo.rating, rejected: photo.rejected)
                        }
                    } catch {
                        if Self.isDiskFull(error) {
                            stop = "“\(Self.folderName(destination))” is full."
                        } else {
                            let message = "\(sidecarDest.lastPathComponent): the labels file couldn't be written (\(error.localizedDescription))"
                            DispatchQueue.main.async { self.failures.append(message) }
                        }
                    }
                }

                // A photo whose JPG was left behind is not wholly copied, so it gets no receipt.
                let whole = ok && options.format == .originals && landed.count == 1 + photo.companions.count
                let receipt = whole ? CopyReceipt(photo: photo, files: landed) : nil
                DispatchQueue.main.async {
                    self.done += 1
                    if let receipt { self.receipts.append(receipt) }
                    if ok { if primarySkipped { self.skipped += 1 } else { self.copied += 1 } }
                }
                if stop != nil { break }
            }
            DispatchQueue.main.async {
                self.stopReason = stop
                self.state = self.cancelFlag ? .cancelled : .finished
                self.currentName = ""
                self.onFinish?()
            }
        }
    }

    // MARK: - One file

    enum CopyResult: Equatable { case copied(URL), skipped(URL), failed(String), stop(String) }

    /// The hidden name a file is written under until it is complete.
    /// Unique per copy: two copies of one photo into one folder at once (the Export sheet and a sidebar drop) must not
    /// delete each other's half-written file.
    static func partialURL(for target: URL) -> URL {
        let token = UUID().uuidString.prefix(8)
        return target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).\(token)\(partialSuffix)")
    }
    static let partialSuffix = ".winnow-partial"

    static func copy(_ source: URL, into folder: URL) -> CopyResult {
        guard let sourceValues = try? source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
            return sourceGone(source, folder: folder) ?? .failed("the original can't be read")
        }
        let size = sourceValues.fileSize ?? -1
        let modified = sourceValues.contentModificationDate
        return place(source.lastPathComponent, from: source, into: folder, size: size) { target in
            let v = try? target.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            // Same size and time can still be another photo (two bodies shooting uncompressed RAW with synced
            // clocks), so the bytes at both ends must match too.
            return v?.fileSize == size && sameSecond(v?.contentModificationDate, modified) && sameEnds(source, target, size: size)
        } write: { partial in
            try FileManager.default.copyItem(at: source, to: partial)
        }
    }

    /// A JPEG of `photo` in `folder`, under the photo's name and with its file date, so both sort alike.
    static func makeJPEG(of photo: Photo, longEdge: Int?, into folder: URL, onSmaller: () -> Void = {}) -> CopyResult {
        guard let made = PhotoRenderer.jpeg(of: photo, longEdge: longEdge) else {
            return sourceGone(photo.url, folder: folder) ?? .failed("a JPG couldn't be made from this photo")
        }
        if made.isSmaller {
            // A card pulled halfway through a photo looks the same as a RAW that can't be developed.
            if let gone = sourceGone(photo.url, folder: folder) { return gone }
            onSmaller()
        }
        let data = made.data
        return place(photo.stem + ".jpg", from: photo.url, into: folder, size: data.count) { target in
            (try? Data(contentsOf: target)) == data
        } isFree: { target in
            !nameBelongsToAnother(target)
        } write: { partial in
            try data.write(to: partial)
            try? FileManager.default.setAttributes([.modificationDate: photo.modified], ofItemAtPath: partial.path)
        }
    }

    /// Another photo or marks file with this name (DSC00001.ARW, DSC00001.xmp) is already there. Both would share one
    /// marks file, so the new JPG would overwrite that photo's labels and look like its other half.
    private static func nameBelongsToAnother(_ target: URL) -> Bool {
        let stem = target.deletingPathExtension().lastPathComponent
        let there = (try? FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)) ?? []
        return there.contains { !$0.hasPrefix(".") && ($0 as NSString).deletingPathExtension.caseInsensitiveCompare(stem) == .orderedSame }
    }

    /// Puts one file into `folder` as `name`: written under a hidden name, flushed, size-checked, then renamed.
    /// Never replaces a file. `isSame` says whether a file already under that name is this very one (then it is
    /// left as it is); any other file keeps its name and this one gets "-1". So does a name nothing uses yet when
    /// `isFree` says no.
    private static func place(_ name: String, from source: URL, into folder: URL, size: Int,
                              isSame: (URL) -> Bool, isFree: (URL) -> Bool = { _ in true },
                              write: (URL) throws -> Void) -> CopyResult {
        let fm = FileManager.default
        let wanted = folder.appendingPathComponent(name)
        do {
            var target = wanted
            var counter = 1
            while true {
                // Same name already there: an earlier copy of this very file is skipped. Anything else (another shoot's
                // DSC00001.ARW, an older half copy) is kept, and this one gets a new name.
                let exists = fm.fileExists(atPath: target.path)
                if exists || !isFree(target) {
                    // The destination is the card's own folder (or a link to it): "already there" would be the original
                    // itself, and the job would look safe with nothing copied. Stop instead.
                    if exists, Self.sameFile(source, target) {
                        return .stop("“\(folderName(folder))” is where the originals already are. Choose a different folder.")
                    }
                    if exists, isSame(target) { return .skipped(target) }
                    target = folder.appendingPathComponent("\(wanted.deletingPathExtension().lastPathComponent)-\(counter).\(wanted.pathExtension)")
                    counter += 1
                    continue
                }

                let partial = partialURL(for: target)
                do {
                    try write(partial)
                } catch {
                    try? fm.removeItem(at: partial)
                    throw error
                }
                // Push the bytes onto the drive itself before the file gets its real name, so a power cut or a yanked
                // drive can't leave a full-size file of garbage that a later run would take for a finished copy.
                Self.flushToDisk(partial)
                let written = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -3
                guard written == size else {
                    try? fm.removeItem(at: partial)
                    return sourceGone(source, folder: folder) ?? .failed("copy was incomplete (\(written) of \(size) bytes)")
                }
                do {
                    // A rename within one folder: the photo appears whole, or not at all. Never replaces a file.
                    try fm.moveItem(at: partial, to: target)
                    return .copied(target)
                } catch CocoaError.fileWriteFileExists {
                    try? fm.removeItem(at: partial)          // someone wrote that name meanwhile: try the next one
                    continue
                } catch {
                    try? fm.removeItem(at: partial)
                    throw error
                }
            }
        } catch {
            if let gone = sourceGone(source, folder: folder) { return gone }
            if Self.isDiskFull(error) { return .stop("“\(folderName(folder))” is full.") }
            return .failed(error.localizedDescription)
        }
    }

    /// When a copy fails, tell "this one file is bad" apart from "the card or the destination is gone", which ends the job.
    private static func sourceGone(_ source: URL, folder: URL) -> CopyResult? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            return .stop("“\(folderName(folder))” is no longer there. Was the drive unplugged?")
        }
        if !fm.fileExists(atPath: source.deletingLastPathComponent().path) {
            return .stop("The card or folder with the originals was removed.")
        }
        return nil
    }

    private static func isDiskFull(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
        if let inner = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return inner.domain == NSPOSIXErrorDomain && inner.code == Int(ENOSPC)
        }
        return false
    }

    private static func sameSecond(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.timeIntervalSince(b)) < 2          // FAT32 keeps times to 2 s, exFAT to 10 ms
    }

    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let ia = try? a.resourceValues(forKeys: key).fileResourceIdentifier,
              let ib = try? b.resourceValues(forKeys: key).fileResourceIdentifier else {
            return a.resolvingSymlinksInPath().standardizedFileURL == b.resolvingSymlinksInPath().standardizedFileURL
        }
        return ia.isEqual(ib)
    }

    /// F_FULLFSYNC: past the drive's own write cache, which a plain fsync on macOS is not.
    /// The first and last 64 KB of both files are equal. They hold the capture details and image data, which differ
    /// between two shots even when their size and time match. Reads 256 KB, not two whole RAWs.
    static func sameEnds(_ a: URL, _ b: URL, size: Int) -> Bool {
        let chunk = 64 * 1024
        guard let fa = try? FileHandle(forReadingFrom: a), let fb = try? FileHandle(forReadingFrom: b) else { return false }
        defer { try? fa.close(); try? fb.close() }
        for offset in Set([0, max(0, size - chunk)]) {
            guard (try? fa.seek(toOffset: UInt64(offset))) != nil, (try? fb.seek(toOffset: UInt64(offset))) != nil,
                  let da = try? fa.read(upToCount: chunk), let db = try? fb.read(upToCount: chunk), da == db else { return false }
        }
        return true
    }

    private static func flushToDisk(_ url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return }
        if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
        close(fd)
    }

    /// Clears half-written files a crash or a power cut left behind in `folder`. Only Winnow's own hidden names.
    /// Leftovers are partials untouched for `olderThan`: a copy still running into the same folder (the Export sheet
    /// and a sidebar drop at once) keeps writing to its partial, so its file is left alone.
    static func removeLeftoverPartials(in folder: URL, olderThan age: TimeInterval = 10 * 60, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(".") && name.hasSuffix(partialSuffix) {
            let url = folder.appendingPathComponent(name)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) >= age { try? fm.removeItem(at: url) }
        }
    }

    static func folderName(_ folder: URL) -> String { folder.lastPathComponent }
}
