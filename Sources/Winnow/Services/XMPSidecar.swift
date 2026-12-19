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
final class SidecarWriter {
    static let shared = SidecarWriter()

    struct Job { var label: ColorLabel?; var rating: Int; var rejected: Bool }

    private let queue = DispatchQueue(label: "winnow.sidecar", qos: .utility)
    private var pending: [URL: Job] = [:]
    private var scheduled = false
    private var reportedError = false

    /// Called on the main queue the first time a write fails (e.g. read-only card).
    var onError: ((String) -> Void)?

    func enqueue(sidecar: URL, label: ColorLabel?, rating: Int, rejected: Bool) {
        queue.async {
            self.pending[sidecar] = Job(label: label, rating: rating, rejected: rejected)
            guard !self.scheduled else { return }
            self.scheduled = true
            self.queue.asyncAfter(deadline: .now() + 0.35) { self.flushLocked() }
        }
    }

    func resetErrorState() { queue.async { self.reportedError = false } }

    /// Synchronous flush (used at quit).
    func flush() { queue.sync { self.flushLocked() } }

    private func flushLocked() {
        scheduled = false
        let jobs = pending
        pending.removeAll()
        for (url, job) in jobs {
            do {
                try XMPSidecar.write(to: url, label: job.label, rating: job.rating, rejected: job.rejected)
            } catch {
                if !reportedError {
                    reportedError = true
                    let msg = "Couldn't write XMP sidecar next to the originals (read-only?). Labels are still saved inside Winnow."
                    DispatchQueue.main.async { self.onError?(msg) }
                }
            }
        }
    }
}
