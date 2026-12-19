import Foundation

/// Reads and writes `xmp:Label` / `xmp:Rating` in sidecar files, the same convention used by
/// Lightroom, Bridge, Capture One and darktable. Existing sidecars are edited in place so
/// develop settings written by other apps are never clobbered.
/// Rating -1 means "rejected" (the Adobe convention).
enum XMPSidecar {
    struct Values {
        var label: ColorLabel?
        var rating: Int?
    }

    /// Default sidecar location: `DSC0001.ARW` → `DSC0001.xmp`.
    static func url(for photoURL: URL) -> URL {
        photoURL.deletingPathExtension().appendingPathExtension("xmp")
    }

    // MARK: Reading

    static func read(_ url: URL) -> Values? {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return nil }
        var values = Values()
        if let raw = firstCapture(in: text, patterns: [#"xmp:Label\s*=\s*"([^"]*)""#, #"<xmp:Label>([^<]*)</xmp:Label>"#]) {
            values.label = ColorLabel(xmpName: raw)
        }
        if let raw = firstCapture(in: text, patterns: [#"xmp:Rating\s*=\s*"(-?\d+)""#, #"<xmp:Rating>\s*(-?\d+)\s*</xmp:Rating>"#]) {
            values.rating = Int(raw)
        }
        return values
    }

    // MARK: Writing

    enum SidecarError: Error { case unreadable, encoding }

    static func write(to sidecar: URL, label: ColorLabel?, rating: Int, rejected: Bool) throws {
        let ratingValue: String? = rejected ? "-1" : (rating > 0 ? String(rating) : nil)
        let exists = FileManager.default.fileExists(atPath: sidecar.path)

        var text: String
        if exists {
            guard let data = try? Data(contentsOf: sidecar),
                  let existing = String(data: data, encoding: .utf8) else { throw SidecarError.unreadable }
            text = existing
        } else {
            if label == nil && ratingValue == nil { return }   // nothing worth a new file
            text = template
        }

        text = setProperty(text, name: "Label", value: label?.xmpName)
        text = setProperty(text, name: "Rating", value: ratingValue)

        // A sidecar we created that no longer carries anything is just clutter — remove it.
        if exists, text.contains("x:xmptk=\"Winnow\""),
           !text.contains("xmp:Label"), !text.contains("xmp:Rating") {
            try? FileManager.default.removeItem(at: sidecar)
            return
        }

        guard let out = text.data(using: .utf8) else { throw SidecarError.encoding }
        try out.write(to: sidecar, options: .atomic)
    }

    // MARK: Text editing helpers

    private static let template = """
    <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Winnow">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:xmp="http://ns.adobe.com/xap/1.0/">
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>
    <?xpacket end="w"?>
    """

    private static func setProperty(_ text: String, name: String, value: String?) -> String {
        var t = text
        let full = NSRange(t.startIndex..., in: t)

        // 1. attribute form: xmp:Label="Red"
        if let re = try? NSRegularExpression(pattern: "\\s+xmp:\(name)\\s*=\\s*\"[^\"]*\""),
           let m = re.firstMatch(in: t, range: full), let r = Range(m.range, in: t) {
            t.replaceSubrange(r, with: value.map { " xmp:\(name)=\"\(escape($0))\"" } ?? "")
            return t
        }
        // 2. element form: <xmp:Label>Red</xmp:Label>
        if let re = try? NSRegularExpression(pattern: "<xmp:\(name)>[^<]*</xmp:\(name)>"),
           let m = re.firstMatch(in: t, range: full), let r = Range(m.range, in: t) {
            t.replaceSubrange(r, with: value.map { "<xmp:\(name)>\(escape($0))</xmp:\(name)>" } ?? "")
            return t
        }
        // 3. not present — add as an attribute on an rdf:Description
        guard let value else { return t }
        return insertAttribute(t, " xmp:\(name)=\"\(escape(value))\"")
    }

    private static func insertAttribute(_ text: String, _ attribute: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "<rdf:Description\\b[^>]*>") else { return text }
        let full = NSRange(text.startIndex..., in: text)
        let matches = re.matches(in: text, range: full)
        // Prefer the Description that already declares the xmp namespace.
        let chosen = matches.first { m in
            Range(m.range, in: text).map { text[$0].contains("xmlns:xmp=") } ?? false
        } ?? matches.first
        guard let m = chosen, let r = Range(m.range, in: text) else { return text }

        let tag = String(text[r])
        var insertion = attribute
        if !tag.contains("xmlns:xmp=") { insertion += " xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\"" }
        let nameEnd = tag.index(tag.startIndex, offsetBy: "<rdf:Description".count)
        let newTag = String(tag[..<nameEnd]) + insertion + String(tag[nameEnd...])
        var out = text
        out.replaceSubrange(r, with: newTag)
        return out
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    /// Compiled once: building an NSRegularExpression costs far more than running it, and a card scan reads
    /// thousands of sidecars.
    nonisolated(unsafe) private static var compiled: [String: NSRegularExpression] = [:]
    private static let compiledLock = NSLock()

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        compiledLock.lock(); defer { compiledLock.unlock() }
        if let re = compiled[pattern] { return re }
        let re = try? NSRegularExpression(pattern: pattern)
        compiled[pattern] = re
        return re
    }

    private static func firstCapture(in text: String, patterns: [String]) -> String? {
        for p in patterns {
            guard let re = regex(p) else { continue }
            let full = NSRange(text.startIndex..., in: text)
            if let m = re.firstMatch(in: text, range: full), m.numberOfRanges > 1,
               let r = Range(m.range(at: 1), in: text) {
                return String(text[r])
            }
        }
        return nil
    }
}

/// Serial, coalescing sidecar writer so rapid keypresses never block the UI.
/// Which exact file a photo is: path, size and modified second. A path alone is not enough, since every camera card
/// has a /DCIM/100MSDCF/DSC00001.ARW and many cards are all named "Untitled".
struct PhotoStamp: Equatable, Codable {
    let path: String
    let size: Int64
    let modifiedSecond: Int

    init(path: String, size: Int64, modifiedSecond: Int) {
        self.path = path; self.size = size; self.modifiedSecond = modifiedSecond
    }

    init(_ photo: Photo) {
        self.init(path: photo.url.path, size: photo.fileSize, modifiedSecond: Int(photo.modified.timeIntervalSince1970))
    }

    /// What is at `path` now, or nil if nothing is.
    static func current(_ path: String) -> PhotoStamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return PhotoStamp(path: path, size: Int64(info.st_size), modifiedSecond: Int(info.st_mtimespec.tv_sec))
    }

    /// True when this exact photo is there again, unchanged.
    var isPresent: Bool { Self.current(path) == self }

    /// The same photo looked for on `volume`: a card that comes back while another one holds its name mounts as
    /// "/Volumes/Untitled 1". Only for that case: `volume` must be a drive named like the old one plus a number, so a
    /// backup drive or folder holding a copy of the card never gets its writes. (The photo check then tells the
    /// right card from another one that took the numbered name.)
    func onVolume(_ volume: URL) -> PhotoStamp? {
        guard let relative = Self.pathOnVolume(path) else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        let newParts = volume.standardizedFileURL.path.split(separator: "/", omittingEmptySubsequences: true)
        guard newParts.count == 2, newParts[0] == "Volumes" else { return nil }
        let old = String(parts[1]), new = String(newParts[1])
        guard new.hasPrefix(old + " "), Int(new.dropFirst(old.count + 1)) != nil else { return nil }
        let root = volume.standardizedFileURL.path
        return PhotoStamp(path: (root.hasSuffix("/") ? root : root + "/") + relative, size: size, modifiedSecond: modifiedSecond)
    }

    /// "/Volumes/Untitled/DCIM/A.ARW" → "DCIM/A.ARW"; the volume itself → "".
    static func pathOnVolume(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return parts.dropFirst(2).joined(separator: "/")
    }
}

final class SidecarWriter {
    static let shared = SidecarWriter()

    struct Job: Codable {
        var photo: PhotoStamp; var label: ColorLabel?; var rating: Int; var rejected: Bool
        /// The sidecar's modified second when this change was made (-1: no sidecar; nil: card already gone). A retry
        /// is skipped if it has changed since: another app's newer edit wins over Winnow's older one.
        var sidecarModified: Int? = nil
    }

    static func modifiedSecond(_ url: URL) -> Int? {
        var info = stat()
        if stat(url.path, &info) == 0 { return Int(info.st_mtimespec.tv_sec) }
        return errno == ENOENT && FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) ? -1 : nil
    }

    private let queue = DispatchQueue(label: "winnow.sidecar", qos: .utility)
    private var pending: [URL: Job] = [:]
    private var scheduled = false
    private var reportedError = false
    /// Writes that failed, kept so they can be tried again: a pulled card loses the last few label changes
    /// otherwise, and on its return the card's older sidecar would win over Winnow's own record.
    /// Saved to disk (next to marks.json), so quitting before the card comes back doesn't lose them.
    private var failed: [URL: Job] = [:]
    private let failedFile: URL

    /// Tests use their own file; the app's lives in Application Support beside marks.json.
    init(failedFile: URL? = nil) {
        self.failedFile = failedFile ?? (MarkStore.directoryOverride ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Winnow", isDirectory: true))
            .appendingPathComponent("unwritten-sidecars.json")
        if let data = try? Data(contentsOf: self.failedFile),
           let saved = try? JSONDecoder().decode([String: Job].self, from: data) {
            failed = Dictionary(uniqueKeysWithValues: saved.map { (URL(fileURLWithPath: $0.key), $0.value) })
        }
    }

    private func saveFailed() {
        if failed.isEmpty { try? FileManager.default.removeItem(at: failedFile); return }
        let byPath = Dictionary(uniqueKeysWithValues: failed.map { ($0.key.path, $0.value) })
        guard let data = try? JSONEncoder().encode(byPath) else { return }
        try? FileManager.default.createDirectory(at: failedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: failedFile, options: .atomic)
    }

    /// Called on the main queue the first time a write fails (e.g. read-only card).
    var onError: ((String) -> Void)?

    func enqueue(sidecar: URL, photo: PhotoStamp, label: ColorLabel?, rating: Int, rejected: Bool) {
        queue.async {
            // The sidecar's time from before Winnow's first unwritten change, not after the card was pulled.
            let earlier = self.pending[sidecar] ?? self.failed[sidecar]
            if self.failed.removeValue(forKey: sidecar) != nil { self.saveFailed() }
            self.pending[sidecar] = Job(photo: photo, label: label, rating: rating, rejected: rejected,
                                        sidecarModified: earlier != nil ? earlier!.sidecarModified : Self.modifiedSecond(sidecar))
            guard !self.scheduled else { return }
            self.scheduled = true
            self.queue.asyncAfter(deadline: .now() + 0.35) { self.flushLocked(report: true) }
        }
    }

    func resetErrorState() { queue.async { self.reportedError = false } }

    /// Synchronous flush (used at quit).
    func flush() { queue.sync { self.flushLocked(report: true) } }

    /// Writes again the failed sidecars under `folder` (a card that came back). A write is retried only when its photo
    /// is there again with the same size and modified time. A job whose photo isn't there (a different card that took
    /// the same name or drive letter) is kept for its own card. A job whose sidecar changed since (labels set in
    /// another app meanwhile) is dropped, so the newer edit wins.
    /// When `folder` is a card back under a new name ("Untitled 1"), jobs for the old name are written there.
    /// Blocking: call off the main thread. Returns how many writes still failed.
    @discardableResult
    func retryFailed(under folder: URL) -> Int {
        queue.sync {
            var remaining = failed
            for (url, job) in failed {
                var target = url, stamp = job.photo
                if !Library.isInside(url, folder) {
                    guard let moved = job.photo.onVolume(folder), let relative = PhotoStamp.pathOnVolume(url.path) else { continue }
                    let root = folder.standardizedFileURL.path
                    target = URL(fileURLWithPath: (root.hasSuffix("/") ? root : root + "/") + relative)
                    stamp = moved
                }
                guard stamp.isPresent else { continue }                  // not this card: keep it for its own
                remaining.removeValue(forKey: url)
                if let then = job.sidecarModified, Self.modifiedSecond(target) != then { continue }   // edited elsewhere
                var ready = job
                ready.photo = stamp
                pending[target] = ready
            }
            if remaining.count != failed.count { failed = remaining; saveFailed() }
            let before = failed.count
            flushLocked(report: false)
            return failed.count - before
        }
    }

    var failedCount: Int { queue.sync { failed.count } }

    private func flushLocked(report: Bool = true) {
        scheduled = false
        let jobs = pending
        pending.removeAll()
        let failedBefore = failed.count
        defer { if failed.count != failedBefore { saveFailed() } }
        for (url, job) in jobs {
            do {
                try XMPSidecar.write(to: url, label: job.label, rating: job.rating, rejected: job.rejected)
            } catch {
                failed[url] = job
                if report, !reportedError {
                    reportedError = true
                    let msg = "Couldn't write XMP sidecar next to the originals (read-only?). Labels are still saved inside Winnow."
                    DispatchQueue.main.async { self.onError?(msg) }
                }
            }
        }
    }
}
