import Foundation

enum FolderScanner {
    /// Lists supported photos in `root`. Blocking — call off the main thread.
    /// RAW+JPEG pairs collapse into one photo (the JPEG becomes a companion).
    /// `marks` is Winnow's own record, which fills in what the sidecars don't say.
    static func scan(_ root: URL, recursive: Bool, marks: MarkStore = .shared) -> [Photo] {
        struct Entry { let url: URL; let size: Int64; let date: Date }
        var entries: [Entry] = []
        var xmps: [String: URL] = [:]            // "dir/stem" or "dir/name.ext" (lowercased) → sidecar

        for file in listFiles(root, recursive: recursive) {
            let url = URL(fileURLWithPath: file.path, isDirectory: false)
            let ext = url.pathExtension.lowercased()
            let dir = url.deletingLastPathComponent().path
            if ext == "xmp" {
                xmps[(dir + "/" + url.deletingPathExtension().lastPathComponent).lowercased()] = url
            } else if FileKinds.isSupported(ext) {
                entries.append(Entry(url: url, size: file.size, date: file.modified))
            }
        }

        // Group by directory + stem so RAW+JPEG pairs can be merged.
        var groups: [String: [Entry]] = [:]
        for e in entries {
            let key = (e.url.deletingLastPathComponent().path + "/" + e.url.deletingPathExtension().lastPathComponent).lowercased()
            groups[key, default: []].append(e)
        }

        var photos: [Photo] = []
        for (key, group) in groups {
            let raws = group.filter { FileKinds.isRAW($0.url.pathExtension) }
            if raws.isEmpty {
                for e in group { photos.append(make(e.url, e.size, e.date, raw: false, companions: [], key: key, xmps: xmps)) }
            } else {
                let companions = group
                    .filter { FileKinds.companionKinds.contains($0.url.pathExtension.lowercased()) }
                    .map(\.url)
                let others = group.filter {
                    !FileKinds.isRAW($0.url.pathExtension) && !FileKinds.companionKinds.contains($0.url.pathExtension.lowercased())
                }
                for e in raws { photos.append(make(e.url, e.size, e.date, raw: true, companions: companions, key: key, xmps: xmps)) }
                for e in others { photos.append(make(e.url, e.size, e.date, raw: false, companions: [], key: key, xmps: xmps)) }
            }
        }

        photos.sort {
            let d0 = $0.url.deletingLastPathComponent().path, d1 = $1.url.deletingLastPathComponent().path
            if d0 != d1 { return d0.localizedStandardCompare(d1) == .orderedAscending }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        // Restore saved decisions. Reading thousands of sidecars one by one was most of a card scan's time, so
        // they're read in parallel; each photo's slot is written by exactly one iteration.
        photos.withUnsafeMutableBufferPointer { buffer in
            DispatchQueue.concurrentPerform(iterations: buffer.count) { i in
                buffer[i].markState = savedState(for: buffer[i], in: marks)
            }
        }

        // Assign stable ids.
        for i in photos.indices {
            photos[i] = Photo(
                id: i, url: photos[i].url, name: photos[i].name, stem: photos[i].stem,
                fileSize: photos[i].fileSize, modified: photos[i].modified, isRAW: photos[i].isRAW,
                companions: photos[i].companions, sidecar: photos[i].sidecar,
                captured: nil, pixelSize: .zero,
                label: photos[i].label, rating: photos[i].rating, rejected: photos[i].rejected)
        }
        return photos
    }

    private static func make(_ url: URL, _ size: Int64, _ date: Date, raw: Bool,
                             companions: [URL], key: String, xmps: [String: URL]) -> Photo {
        let name = url.lastPathComponent
        let dir = url.deletingLastPathComponent().path
        let sidecar = xmps[key] ?? xmps[(dir + "/" + name).lowercased()]

        return Photo(id: 0, url: url, name: name, stem: url.deletingPathExtension().lastPathComponent,
                     fileSize: size, modified: date, isRAW: raw, companions: companions, sidecar: sidecar)
    }

    /// Decisions: sidecar wins where it has an opinion, local store fills the gaps.
    private static func savedState(for p: Photo, in marks: MarkStore) -> MarkState {
        var state = marks.state(for: p.fingerprint) ?? MarkState(label: nil, rating: 0, rejected: false)
        if let sidecar = p.sidecar, let values = XMPSidecar.read(sidecar) {
            if let label = values.label { state.label = label.rawValue }
            if let rating = values.rating {
                if rating < 0 { state.rejected = true } else { state.rating = rating; state.rejected = false }
            }
        }
        return state
    }

    struct ListedFile: Equatable { let path: String; let size: Int64; let modified: Date }

    /// Regular files in `root` (and its subfolders when `recursive`), skipping hidden names and the insides of
    /// packages such as .app or .photoslibrary. Symbolic links are not followed.
    ///
    /// Uses readdir and fstatat directly: on a 3,000-photo exFAT card, FileManager's enumerator spent about 280 ms
    /// of CPU on top of the ~300 ms the card itself takes, and this spends a few ms.
    static func listFiles(_ root: URL, recursive: Bool) -> [ListedFile] {
        var out: [ListedFile] = []
        // Start from the real path, as FileManager's enumerator did (/var/… is reported as /private/var/…), so
        // thumbnail cache keys and paths stay the same as before.
        var pending = [realpath(root.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? root.standardizedFileURL.path]
        var isRoot = true
        while let dir = pending.popLast() {
            defer { isRoot = false }
            if !isRoot && isPackage(dir) { continue }
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            let dupFD = dup(fd)
            guard dupFD >= 0, let stream = fdopendir(dupFD) else { if dupFD >= 0 { close(dupFD) }; continue }
            defer { closedir(stream) }
            let prefix = dir.hasSuffix("/") ? dir : dir + "/"
            while let entry = readdir(stream) {
                let name = withUnsafePointer(to: entry.pointee.d_name) {
                    String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
                }
                if name.hasPrefix(".") { continue }      // ".", "..", and hidden files, as before
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                // The hidden flag too, as FileManager's skipsHiddenFiles did: on FAT and exFAT cards it is the
                // Windows or camera "hidden" attribute.
                if info.st_flags & UInt32(UF_HIDDEN) != 0 { continue }
                switch info.st_mode & S_IFMT {
                case S_IFREG:
                    let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                        + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
                    out.append(ListedFile(path: prefix + name, size: Int64(info.st_size), modified: modified))
                case S_IFDIR:
                    if recursive { pending.append(prefix + name) }
                default:
                    continue
                }
            }
        }
        return out
    }

    /// A folder macOS shows as a single file (an app, a Photos library). Only folders are asked, and there are few.
    private static func isPackage(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }
}
