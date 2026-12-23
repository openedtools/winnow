import Foundation

/// Which exact file a photo is: path, size and modified second. The one "same photo" key in the app.
///
/// `Photo.id` is only a position in the list and shifts when photos are removed; a path alone is not enough either,
/// since every camera card has a /DCIM/100MSDCF/DSC00001.ARW and many cards are all named "Untitled". A stamp stays
/// true across a wait (a delete finishing later, a card pulled and put back) and tells two cards' files apart.
///
/// Its stored properties are saved in unwritten-sidecars.json, so their names must not change.
struct PhotoStamp: Hashable, Codable {
    let path: String
    let size: Int64
    let modifiedSecond: Int

    init(path: String, size: Int64, modifiedSecond: Int) {
        self.path = path; self.size = size; self.modifiedSecond = modifiedSecond
    }

    init(_ photo: Photo) {
        self.init(path: photo.url.path, size: photo.fileSize, modifiedSecond: Int(photo.modified.timeIntervalSince1970))
    }

    /// "path|size|modifiedSecond": the string form, for caches and job queues keyed by text. Never parse it except
    /// through `path(fromKey:)`; a path may itself contain "|".
    var key: String { "\(path)|\(size)|\(modifiedSecond)" }

    /// "/Volumes/X/A.ARW|1234|1700000000" → "/Volumes/X/A.ARW": a `key`'s path, read from the right because a path
    /// may contain "|".
    static func path(fromKey key: Substring) -> String {
        var rest = key
        for _ in 0..<2 { if let bar = rest.lastIndex(of: "|") { rest = rest[..<bar] } }
        return String(rest)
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

extension Photo {
    /// Which exact file this photo is. See `PhotoStamp`.
    var stamp: PhotoStamp { PhotoStamp(self) }
}
