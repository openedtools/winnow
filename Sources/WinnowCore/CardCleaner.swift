import Foundation

/// Deletes photos from disk — the "clear the rejects off the card" half of culling.
///
/// Everything here is deliberately conservative:
///  * a photo's RAW goes first; its sidecar and paired JPEG are only touched once the RAW is gone,
///    so a failed delete never strips a photo of its labels;
///  * the default is the Trash (recoverable); permanent deletion is a separate, explicit mode;
///  * failures are collected and reported, never swallowed, and never stop the rest.
enum CardCleaner {
    enum Mode { case trash, permanent }

    struct Plan {
        var photos: [Photo]
        var files: [URL]
        var bytes: Int64
        /// Photos that carry a color label or star rating — the ones you probably meant to keep.
        var marked: Int
        var count: Int { photos.count }
    }

    struct Outcome {
        /// `Photo.id`s whose main file is gone.
        var deleted: Set<Int> = []
        var failures: [String] = []
        var bytes: Int64 = 0
    }

    /// Every file that belongs to a photo: the RAW, its paired JPEG(s), its XMP sidecar.
    static func files(for photo: Photo) -> [URL] {
        var urls = [photo.url] + photo.companions
        let sidecar = photo.sidecar ?? XMPSidecar.url(for: photo.url)
        if FileManager.default.fileExists(atPath: sidecar.path) { urls.append(sidecar) }
        return urls
    }

    static func plan(_ photos: [Photo]) -> Plan {
        var files: [URL] = []
        var bytes: Int64 = 0
        for photo in photos {
            let urls = Self.files(for: photo)
            files += urls
            for url in urls {
                bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        let marked = photos.filter { $0.label != nil || $0.rating > 0 }.count
        return Plan(photos: photos, files: files, bytes: bytes, marked: marked)
    }

    /// Photos in `all` that were not copied and carry no label or rating — safe-looking leftovers
    /// once the keepers are safely somewhere else. Rejected photos count as leftovers.
    static func leftovers(in all: [Photo], excluding exported: [Photo]) -> [Photo] {
        let kept = Set(exported.map(\.id))
        return all.filter { !kept.contains($0.id) && $0.label == nil && $0.rating == 0 }
    }

    typealias Remover = (URL, Mode) throws -> Void

    static let defaultRemover: Remover = { url, mode in
        switch mode {
        case .trash: try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        case .permanent: try FileManager.default.removeItem(at: url)
        }
    }

    /// Synchronous core (tests call this directly; the app wraps it in `run`).
    static func delete(_ photos: [Photo], mode: Mode, remover: Remover = defaultRemover,
                       progress: ((Int, Int) -> Void)? = nil) -> Outcome {
        var outcome = Outcome()
        for (index, photo) in photos.enumerated() {
            progress?(index, photos.count)
            let size = Int64((try? photo.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            do {
                try remover(photo.url, mode)
            } catch {
                outcome.failures.append("\(photo.name): \(error.localizedDescription)")
                continue                                           // keep its sidecar and JPEG
            }
            outcome.deleted.insert(photo.id)
            outcome.bytes += size

            var rest = photo.companions
            let sidecar = photo.sidecar ?? XMPSidecar.url(for: photo.url)
            if FileManager.default.fileExists(atPath: sidecar.path) { rest.append(sidecar) }
            for url in rest {
                let extra = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                do { try remover(url, mode); outcome.bytes += extra }
                catch { outcome.failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        progress?(photos.count, photos.count)
        return outcome
    }

    /// Off the main thread, result back on it.
    static func run(_ photos: [Photo], mode: Mode, progress: @escaping (Int, Int) -> Void,
                    completion: @escaping (Outcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = delete(photos, mode: mode) { done, total in
                DispatchQueue.main.async { progress(done, total) }
            }
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    // MARK: - Only what is safely copied

    /// Deletes each photo only after reading it and its copy from start to end and finding them the same. A photo
    /// whose copy is missing, changed or can't be read stays, and is reported. `goOn` is asked between photos and
    /// between chunks; once it says no, nothing more is deleted.
    static func deleteCopied(_ receipts: [CopyReceipt], remover: Remover = defaultRemover, goOn: () -> Bool = { true },
                             progress: ((Int) -> Void)? = nil) -> Outcome {
        var outcome = Outcome()
        for (index, receipt) in receipts.enumerated() {
            guard goOn() else { break }
            progress?(index)
            let name = receipt.photo.name
            guard receipt.files.first?.original == receipt.photo.url,
                  Set(receipt.files.map(\.original)) == Set([receipt.photo.url] + receipt.photo.companions) else {
                outcome.failures.append("\(name): not all of its files were copied")
                continue
            }
            guard receipt.files.allSatisfy({ sameBytes($0.original, $0.copy, goOn: goOn) }), labelsCopied(receipt) else {
                if goOn() { outcome.failures.append("\(name): its copy isn't exactly the same") }
                continue
            }
            guard goOn() else { break }
            let one = delete([receipt.photo], mode: .permanent, remover: remover)
            outcome.deleted.formUnion(one.deleted)
            outcome.failures += one.failures
            outcome.bytes += one.bytes
        }
        return outcome
    }

    /// A labels file goes with its photo, so there must be one beside the copy too.
    private static func labelsCopied(_ receipt: CopyReceipt) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: (receipt.photo.sidecar ?? XMPSidecar.url(for: receipt.photo.url)).path) else { return true }
        return fm.fileExists(atPath: XMPSidecar.url(for: receipt.files[0].copy).path)
    }

    /// Every byte of two different files is equal. The same file under two names is not a copy.
    static func sameBytes(_ a: URL, _ b: URL, goOn: () -> Bool = { true }) -> Bool {
        guard !ExportJob.sameFile(a, b), let fa = try? FileHandle(forReadingFrom: a) else { return false }
        defer { try? fa.close() }
        guard let fb = try? FileHandle(forReadingFrom: b) else { return false }
        defer { try? fb.close() }
        // From the drives themselves: what is still in memory from the copy would prove nothing.
        _ = fcntl(fa.fileDescriptor, F_NOCACHE, 1)
        _ = fcntl(fb.fileDescriptor, F_NOCACHE, 1)
        let chunk = 4 << 20
        while goOn() {
            let equal: Bool? = autoreleasepool {
                guard let da = try? fa.read(upToCount: chunk) ?? Data(), let db = try? fb.read(upToCount: chunk) ?? Data(), da == db else { return false }
                return da.isEmpty ? true : nil
            }
            if let equal { return equal }
        }
        return false
    }

    /// "Untitled", the volume a file lives on, and whether it looks like removable media.
    static func volumeInfo(for url: URL) -> (name: String, external: Bool) {
        let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey])
        let name = values?.volumeName ?? url.deletingLastPathComponent().lastPathComponent
        let isRoot = values?.volumeIsRootFileSystem ?? false
        let internalDisk = values?.volumeIsInternal ?? true
        return (name, !(isRoot || internalDisk))
    }
}
