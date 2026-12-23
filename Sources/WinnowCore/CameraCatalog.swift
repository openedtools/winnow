import Foundation

/// One photo the camera offers over Wi-Fi.
struct CameraPhoto: Identifiable, Hashable {
    let id: String              // the camera's object id
    let title: String           // file name, such as DSC01234.JPG
    let date: Date?
    let dateText: String?       // the date as the camera wrote it
    let original: Rendition?    // the photo as shot; Sony cameras leave this out for RAW
    let preview: Rendition?     // the largest smaller JPEG (about 2 megapixels)
    let thumbnail: URL?

    struct Rendition: Hashable {
        let url: URL
        let size: Int64?
        let mime: String
    }

    /// What a download fetches: the original when the camera offers it, else its biggest preview.
    var best: Rendition? { original ?? preview }

    func rendition(_ size: CameraDownloadSize) -> Rendition? { size == .smaller ? preview ?? original : best }
    var isPreviewOnly: Bool { original == nil && preview != nil }
}

/// What to bring over: the photo as shot, or the camera's own smaller JPEG, which leaves the big file on the camera.
enum CameraDownloadSize: String {
    case full, smaller
}

/// One answer to "what is in this folder?": a page of folders and photos.
struct CameraPage {
    var folders: [String] = []
    var photos: [CameraPhoto] = []
    var returned = 0
    /// How many there are in all; 0 when the camera doesn't say.
    var total = 0

    /// Reads a Browse answer. Its `Result` holds a second XML document (DIDL-Lite), escaped inside the first.
    static func parse(_ data: Data, base: URL) -> CameraPage? {
        guard let soap = XMLNode.parse(data), let resultNode = soap.first("Result") else { return nil }
        var page = CameraPage()
        page.total = Int(soap.first("TotalMatches")?.trimmedText ?? "") ?? 0
        let didlText = resultNode.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if didlText.isEmpty { return page }
        guard let didl = XMLNode.parse(didlText) else { return nil }
        for node in didl.first("DIDL-Lite")?.children ?? didl.children {
            switch node.name {
            case "container":
                if let id = node.attr("id") { page.folders.append(id) }
            case "item":
                if let photo = photo(from: node, base: base) { page.photos.append(photo) }
            default: break
            }
        }
        // Believe the page itself over a count that is missing or too low.
        page.returned = max(Int(soap.first("NumberReturned")?.trimmedText ?? "") ?? 0, page.folders.count + page.photos.count)
        return page
    }

    static func photo(from item: XMLNode, base: URL) -> CameraPhoto? {
        guard let id = item.attr("id") else { return nil }
        let cls = item.child("class")?.trimmedText ?? ""
        var original: CameraPhoto.Rendition?
        var preview: CameraPhoto.Rendition?
        var previewRank = -1
        var thumb: URL?
        var thumbRank = -1
        for res in item.children where res.name == "res" {
            guard let url = URL(string: res.trimmedText, relativeTo: base)?.absoluteURL else { continue }
            let info = res.attr("protocolInfo") ?? ""
            let fields = info.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let mime = fields.count > 2 ? fields[2].lowercased() : ""
            let extra = fields.count > 3 ? fields[3].uppercased() : ""
            let size = res.attr("size").flatMap { Int64($0) }
            let rendition = CameraPhoto.Rendition(url: url, size: size, mime: mime)
            if extra.contains("JPEG_TN") || extra.contains("PNG_TN") {
                if thumbRank < 2 { thumb = url; thumbRank = 2 }
            } else if extra.contains("JPEG_SM") {
                if thumbRank < 1 { thumb = url; thumbRank = 1 }
                if previewRank < 1 { preview = rendition; previewRank = 1 }
            } else if extra.contains("JPEG_MED") {
                if previewRank < 2 { preview = rendition; previewRank = 2 }
            } else if extra.contains("JPEG_LRG") {
                if previewRank < 3 { preview = rendition; previewRank = 3 }
            } else if mime.hasPrefix("image/") {
                original = rendition
            }
        }
        // Only photos: the a7 II's movies, if it ever lists any, are left out.
        guard cls.contains("imageItem") || original != nil || preview != nil else { return nil }
        let title = item.child("title")?.trimmedText ?? id
        let date = item.child("date").flatMap { parseDate($0.trimmedText) }
        return CameraPhoto(id: id, title: title, date: date, dateText: item.child("date")?.trimmedText,
                           original: original, preview: preview, thumbnail: thumb)
    }

    /// Camera dates are local time, usually with no zone ("2026-12-19T10:01:00"); read those in the iPad's zone.
    static func parseDate(_ text: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: text) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: text) { return d }
        }
        return nil
    }
}

/// Everything the camera offered.
struct CameraListing {
    /// Newest first, like a camera's own playback.
    var photos: [CameraPhoto] = []
    /// False when part of it didn't come through: the Wi-Fi dropped, or a folder could not be read.
    var complete = true

    typealias Browse = (_ folder: String, _ start: Int) async throws -> CameraPage

    /// Reads the first of `roots` that holds photos, folder by folder and page by page. Keeps what it has when the
    /// camera goes away partway. Throws when that leaves nothing, or when it was cancelled.
    static func read(roots: [String], progress: (Int) -> Void = { _ in }, note: (String) -> Void = { _ in },
                     browse: Browse) async throws -> CameraListing {
        var lost: Error?
        for root in roots {
            var listing = CameraListing()
            var seen: Set<String> = [root]
            do {
                try await walk(root, depth: 0, into: &listing, seen: &seen, progress: progress, note: note, browse: browse)
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                note("Browse \(root) stopped: \(error.localizedDescription)")
                listing.complete = false
                lost = error
            }
            guard !listing.photos.isEmpty else { continue }
            note("Using \(root): \(listing.photos.count) photos" + (listing.complete ? "" : ", not all of them"))
            listing.photos.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            return listing
        }
        if let lost { throw lost }
        return CameraListing()
    }

    /// `seen` holds every folder and photo so far: a camera that repeats itself must not list twice or go on forever.
    private static func walk(_ id: String, depth: Int, into listing: inout CameraListing, seen: inout Set<String>,
                             progress: (Int) -> Void, note: (String) -> Void, browse: Browse) async throws {
        var start = 0
        while true {
            let page: CameraPage
            do { page = try await browse(id, start) } catch {
                // No answer at all ends the whole list; one folder it can't read costs only that folder.
                if error is URLError || error is CancellationError || Task.isCancelled { throw error }
                note("Browse \(id) failed: \(error.localizedDescription)")
                listing.complete = false
                return
            }
            let folders = page.folders.filter { seen.insert($0).inserted }
            let photos = page.photos.filter { seen.insert($0.id).inserted }
            for folder in folders where depth < 5 {
                try await walk(folder, depth: depth + 1, into: &listing, seen: &seen, progress: progress, note: note, browse: browse)
            }
            listing.photos += photos
            progress(listing.photos.count)
            start += page.returned
            if page.returned == 0 || (page.total > 0 && start >= page.total) || (folders.isEmpty && photos.isEmpty) { return }
        }
    }
}

/// Which photos stay picked when the list is read again. Works with keys, since the camera may give new ids.
struct CameraPicks {
    /// Picked before, but missing from a list that was cut short: they may be back in the next one.
    private var waiting: Set<String> = []

    /// Returns the photos of the new list to pick.
    mutating func carry(_ picked: Set<String>, into found: Set<String>, complete: Bool) -> Set<String> {
        let wanted = picked.union(waiting)
        waiting = complete ? [] : wanted.subtracting(found)
        return wanted.intersection(found)
    }
}

/// Where downloads go. Nothing is ever overwritten.
enum CameraFiles {
    /// How much more room these downloads need, or nil when they fit. Leaves some space spare, doesn't count photos
    /// already here, and can't count the ones whose size the camera keeps to itself.
    static func spaceShort(for photos: [(CameraPhoto, CameraPhoto.Rendition)], in folder: URL, free: Int64?,
                           spare: Int64 = 200_000_000) -> Int64? {
        guard let free else { return nil }
        let needed = photos.filter { target(for: $0.0, $0.1, in: folder).isNew }.compactMap(\.1.size).reduce(0, +)
        guard needed > 0, needed > free - spare else { return nil }
        return needed - (free - spare)
    }

    /// Where a photo goes, and whether it still has to be fetched: the very same photo may already be there.
    static func target(for photo: CameraPhoto, _ rendition: CameraPhoto.Rendition, in folder: URL) -> (URL, isNew: Bool) {
        let fm = FileManager.default
        var name = (photo.title as NSString).lastPathComponent
        if name.isEmpty { name = "photo.jpg" }
        // The smaller copy is always a JPEG, also of a RAW: give it a .JPG name so it isn't mistaken for the original.
        if rendition != photo.original, !["jpg", "jpeg"].contains((name as NSString).pathExtension.lowercased()) {
            name = ((name as NSString).deletingPathExtension) + ".JPG"
        }
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            let have = (try? fm.attributesOfItem(atPath: candidate.path)[.size] as? Int64) ?? -1
            if let size = rendition.size, have == size { return (candidate, false) }
            candidate = folder.appendingPathComponent("\(stem) \(n).\(ext)")
            n += 1
        }
        return (candidate, true)
    }

    /// The file with the same name stem (DSC01234.JPG, DSC01234 2.JPG, …) that already holds exactly these bytes.
    static func alreadyHave(_ temp: URL, like target: URL, in folder: URL) -> URL? {
        let fm = FileManager.default
        let stem = target.deletingPathExtension().lastPathComponent
        let base = stem.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression)
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.first { name in
            let s = (name as NSString).deletingPathExtension
            guard s == base || s.hasPrefix(base + " ") else { return false }
            return fm.contentsEqual(atPath: folder.appendingPathComponent(name).path, andPath: temp.path)
        }.map(folder.appendingPathComponent)
    }
}
