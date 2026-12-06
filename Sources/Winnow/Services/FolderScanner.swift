import Foundation

enum FolderScanner {
    /// Lists supported photos in `root`. Blocking — call off the main thread.
    /// RAW+JPEG pairs collapse into one photo (the JPEG becomes a companion).
    static func scan(_ root: URL, recursive: Bool) -> [Photo] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = fm.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        struct Entry { let url: URL; let size: Int64; let date: Date }
        var entries: [Entry] = []
        var xmps: [String: URL] = [:]            // "dir/stem" or "dir/name.ext" (lowercased) → sidecar

        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if !recursive { walker.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let ext = url.pathExtension.lowercased()
            let dir = url.deletingLastPathComponent().path
            if ext == "xmp" {
                xmps[(dir + "/" + url.deletingPathExtension().lastPathComponent).lowercased()] = url
            } else if FileKinds.isSupported(ext) {
                entries.append(Entry(url: url, size: Int64(values?.fileSize ?? 0), date: values?.contentModificationDate ?? .distantPast))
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

        // Assign stable ids and restore saved decisions.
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

        var p = Photo(id: 0, url: url, name: name, stem: url.deletingPathExtension().lastPathComponent,
                      fileSize: size, modified: date, isRAW: raw, companions: companions, sidecar: sidecar)

        // Decisions: sidecar wins where it has an opinion, local store fills the gaps.
        var state = MarkStore.shared.state(for: p.fingerprint) ?? MarkState(label: nil, rating: 0, rejected: false)
        if let sidecar, let values = XMPSidecar.read(sidecar) {
            if let label = values.label { state.label = label.rawValue }
            if let rating = values.rating {
                if rating < 0 { state.rejected = true } else { state.rating = rating; state.rejected = false }
            }
        }
        p.markState = state
        return p
    }
}
