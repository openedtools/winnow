import Foundation
import ImageIO
import CoreGraphics
import CryptoKit
import UniformTypeIdentifiers

final class ImageBox {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
    var cost: Int { image.bytesPerRow * image.height }
}

enum Priority {
    static let background = 0
    static let near = 5
    static let visible = 10
    static let neighbor = 50
    static let current = 100
}

/// Everything that touches pixels: grid thumbnails, loupe previews, full-resolution decodes.
///
/// Speed comes from asking ImageIO for the JPEG preview that every RAW file carries
/// instead of developing the RAW (~15 ms vs ~700 ms per frame on 24 MP Sony files).
/// Thumbnails are also cached on disk so re-opening a card never re-reads the RAWs.
final class ImagePipeline {
    static let shared = ImagePipeline()

    static let thumbPixels = 480

    /// Thumbnail and loupe preview decodes in parallel (they share one scheduler): one per core, 4 to 12. Decoding is CPU-bound on an SSD; the main
    /// thread runs at a higher priority than these jobs, and what is on screen still jumps the queue.
    static func decodeWorkers(cores: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int {
        min(12, max(4, cores))
    }
    #if os(iOS)
    /// As many pixels as the longest iPad screen has. Five previews (the photo and two either side) then fit in the
    /// smaller cache below; at 4096 they would push each other out and every swipe would decode again.
    static let previewPixels = 2800
    #else
    static let previewPixels = 4096
    #endif

    /// Images and their jobs are keyed by `PhotoStamp.key` (path, size and modified second), not the path alone: a job
    /// still running for card A's DSC00001.ARW must not hand its picture to card B's.
    private let thumbCache = NSCache<NSString, ImageBox>()
    private let previewCache = NSCache<NSString, ImageBox>()
    private let fullCache = NSCache<NSString, ImageBox>()

    private let scheduler = Scheduler(maxConcurrent: ImagePipeline.decodeWorkers())
    private let fullScheduler = Scheduler(maxConcurrent: 1)
    private let metaScheduler = Scheduler(maxConcurrent: 3, qos: .utility)

    /// Capture time and size found while making each thumbnail, so the background pass never opens a RAW a second
    /// time just for them. Parsing a RAW's metadata again later costs about 9 ms of CPU per photo; reading it in the
    /// same open as the thumbnail costs about 1 ms.
    private var metaByPath: [String: PhotoMeta] = [:]
    private let metaLock = NSLock()

    private var waiters: [String: [(CGImage?) -> Void]] = [:]
    private let waitLock = NSLock()
    private let diskDir: URL

    /// - Parameter directory: where thumbnails are cached; the app's own cache folder unless a test says otherwise.
    init(directory: URL? = nil) {
        #if os(iOS)
        // An iPad has far less memory to spare than a Mac, and iOS ends apps that use too much.
        thumbCache.totalCostLimit = 120 * 1024 * 1024
        previewCache.totalCostLimit = 160 * 1024 * 1024
        fullCache.totalCostLimit = 200 * 1024 * 1024
        #else
        thumbCache.totalCostLimit = 220 * 1024 * 1024
        previewCache.totalCostLimit = 400 * 1024 * 1024
        fullCache.totalCostLimit = 700 * 1024 * 1024
        #endif
        fullCache.countLimit = 3

        diskDir = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Winnow/thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        DispatchQueue.global(qos: .utility).async { [diskDir] in Self.trimDiskCache(diskDir) }
    }

    // MARK: - Thumbnails (grid)

    func cachedThumbnail(_ photo: Photo) -> CGImage? {
        thumbCache.object(forKey: photo.stamp.key as NSString)?.image
    }

    func loadThumbnail(_ photo: Photo, priority: Int, completion: @escaping (CGImage?) -> Void) {
        let key = "t|" + photo.stamp.key   // a job for another card's same path must not answer this one
        if let hit = thumbCache.object(forKey: photo.stamp.key as NSString) { completion(hit.image); return }
        enqueue(key: key, priority: priority, scheduler: scheduler, completion: completion) { [self] in
            let image = makeThumbnail(photo)
            if let image {
                thumbCache.setObject(ImageBox(image), forKey: photo.stamp.key as NSString, cost: ImageBox(image).cost)
            }
            return image
        }
    }

    /// The capture time and size the thumbnail job found, if it has run for this photo.
    func cachedMeta(_ photo: Photo) -> PhotoMeta? {
        metaLock.lock(); defer { metaLock.unlock() }
        return metaByPath[photo.stamp.key]
    }

    private func remember(_ meta: PhotoMeta, for photo: Photo) {
        metaLock.lock(); metaByPath[photo.stamp.key] = meta; metaLock.unlock()
    }

    // MARK: - Previews (loupe)

    func cachedPreview(_ photo: Photo) -> CGImage? {
        previewCache.object(forKey: photo.stamp.key as NSString)?.image
    }

    func loadPreview(_ photo: Photo, priority: Int, completion: @escaping (CGImage?) -> Void) {
        let key = "p|" + photo.stamp.key
        if let hit = previewCache.object(forKey: photo.stamp.key as NSString) { completion(hit.image); return }
        enqueue(key: key, priority: priority, scheduler: scheduler, completion: completion) { [self] in
            let image = Self.quickPicture(photo, maxPixel: Self.previewPixels)
            if let image {
                previewCache.setObject(ImageBox(image), forKey: photo.stamp.key as NSString, cost: ImageBox(image).cost)
            }
            return image
        }
    }

    /// Drops queued preview jobs that aren't in `keep` (paths) — used while arrowing quickly.
    func cancelPreviews(except keep: Set<String>) {
        let removed = scheduler.cancel { $0.hasPrefix("p|") && !keep.contains(PhotoStamp.path(fromKey: $0.dropFirst(2))) }
        dropWaiters(removed)
    }

    // MARK: - Full resolution (100% zoom / focus check)

    func cachedFull(_ photo: Photo) -> CGImage? {
        fullCache.object(forKey: photo.stamp.key as NSString)?.image
    }

    func loadFull(_ photo: Photo, completion: @escaping (CGImage?) -> Void) {
        let key = "f|" + photo.stamp.key
        if let hit = fullCache.object(forKey: photo.stamp.key as NSString) { completion(hit.image); return }
        // Only the newest request matters — drop any older ones still waiting.
        let removed = fullScheduler.cancel { $0 != key }
        dropWaiters(removed)
        enqueue(key: key, priority: Priority.current, scheduler: fullScheduler, completion: completion) { [self] in
            let image = PhotoRenderer.fullPicture(photo.url, isRAW: photo.isRAW, maxPixel: 16000)
            if let image {
                fullCache.setObject(ImageBox(image), forKey: photo.stamp.key as NSString, cost: ImageBox(image).cost)
            }
            return image
        }
    }

    // MARK: - Metadata

    func loadMeta(_ photo: Photo, priority: Int, completion: @escaping (PhotoMeta?) -> Void) {
        let url = photo.url
        metaScheduler.submit(key: "m|" + url.path, priority: priority) {
            let meta = ExifReader.meta(url)
            DispatchQueue.main.async { completion(meta) }
        }
    }

    func loadExif(_ photo: Photo, completion: @escaping (ExifDetail?) -> Void) {
        let url = photo.url
        metaScheduler.submit(key: "e|" + url.path, priority: Priority.current) {
            let detail = ExifReader.detail(url)
            DispatchQueue.main.async { completion(detail) }
        }
    }

    // MARK: - Housekeeping

    func resetForNewFolder() {
        // Kept across folders: it is keyed by path, size and modified time, so reopening a folder reuses it.
        metaLock.lock(); if metaByPath.count > 100_000 { metaByPath.removeAll() }; metaLock.unlock()
        scheduler.cancelAll()
        fullScheduler.cancelAll()
        metaScheduler.cancelAll()
        waitLock.lock(); waiters.removeAll(); waitLock.unlock()
        previewCache.removeAllObjects()
        fullCache.removeAllObjects()
    }

    func clearDiskCache() {
        try? FileManager.default.removeItem(at: diskDir)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        thumbCache.removeAllObjects()
    }

    var diskCacheBytes: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: diskDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: - Job plumbing

    private func enqueue(key: String, priority: Int, scheduler: Scheduler,
                         completion: @escaping (CGImage?) -> Void,
                         work: @escaping () -> CGImage?) {
        waitLock.lock()
        let alreadyInFlight = waiters[key] != nil
        waiters[key, default: []].append(completion)
        waitLock.unlock()

        // A job for this key is already queued or running: just join it (and raise its priority).
        if alreadyInFlight {
            scheduler.bump(key: key, priority: priority)
            return
        }

        scheduler.submit(key: key, priority: priority) { [self] in
            let image = work()
            waitLock.lock()
            let callbacks = waiters.removeValue(forKey: key) ?? []
            waitLock.unlock()
            if !callbacks.isEmpty {
                DispatchQueue.main.async { callbacks.forEach { $0(image) } }
            }
        }
    }

    private func dropWaiters(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        waitLock.lock()
        keys.forEach { waiters.removeValue(forKey: $0) }
        waitLock.unlock()
    }

    // MARK: - Decoding

    private func makeThumbnail(_ photo: Photo) -> CGImage? {
        let cacheURL = diskURL(for: photo)
        if let src = CGImageSourceCreateWithURL(cacheURL as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            if let meta = Self.storedMeta(src) { remember(meta, for: photo) }
            return img
        }
        // One open of the RAW for both the thumbnail and its capture time and size.
        guard let src = CGImageSourceCreateWithURL(photo.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]
        guard let img = Self.embedded(photo, maxPixel: Self.thumbPixels)
                ?? CGImageSourceCreateThumbnailAtIndex(src, 0, Self.thumbOptions(maxPixel: Self.thumbPixels, always: false) as CFDictionary) else { return nil }
        var stored: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
        if let props {
            let meta = ExifReader.meta(from: props)
            remember(meta, for: photo)
            stored[kCGImagePropertyExifDictionary] = Self.metaProperties(meta, captured: ExifReader.capturedString(props))
        }
        // Written under a temporary name and renamed when complete, so a crash mid-write can't leave a truncated
        // file that is trusted from then on.
        let partial = cacheURL.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
        if let dest = CGImageDestinationCreateWithURL(partial as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, stored as CFDictionary)
            if CGImageDestinationFinalize(dest) {
                _ = rename(partial.path, cacheURL.path)
            }
            try? FileManager.default.removeItem(at: partial)
        }
        return img
    }

    /// A cached thumbnail carries its RAW's capture time and display size: the time in the JPEG's own
    /// DateTimeOriginal, the size in a tagged UserComment ("winnow-meta-1 6000x4000"; ImageIO rewrites the pixel
    /// dimension tags to the thumbnail's size). Older cache files have no tag and fall back to reading the RAW.
    static let metaMarker = "winnow-meta-1"

    static func metaProperties(_ meta: PhotoMeta, captured: String?) -> [CFString: Any] {
        var exif: [CFString: Any] = [
            kCGImagePropertyExifUserComment: "\(metaMarker) \(Int(meta.size.width))x\(Int(meta.size.height))",
        ]
        if let captured { exif[kCGImagePropertyExifDateTimeOriginal] = captured }
        return exif
    }

    static func storedMeta(_ src: CGImageSource) -> PhotoMeta? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
              let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let comment = exif[kCGImagePropertyExifUserComment as String] as? String else { return nil }
        let parts = comment.split(separator: " ")
        guard parts.count == 2, parts[0] == metaMarker else { return nil }
        let dims = parts[1].split(separator: "x").compactMap { Double($0) }
        guard dims.count == 2 else { return nil }
        return PhotoMeta(captured: ExifReader.parseDate(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String),
                         size: CGSize(width: dims[0], height: dims[1]))
    }

    private static func thumbOptions(maxPixel: Int, always: Bool) -> [CFString: Any] {
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        options[always ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
        return options
    }

    /// The picture for looking, not for 100% zoom: the JPEG inside a RAW, or the photo itself scaled down.
    private static func quickPicture(_ photo: Photo, maxPixel: Int) -> CGImage? {
        embedded(photo, maxPixel: maxPixel) ?? decode(photo.url, maxPixel: maxPixel, always: false)
    }

    /// For `FocusCheck`. Not kept: the previews around the photo on screen need that room.
    static func focusPicture(_ photo: Photo) -> CGImage? { quickPicture(photo, maxPixel: FocusCheck.pixels) }

    /// On iPhone and iPad Winnow finds the JPEG inside the RAW itself, as the Windows app does, instead of trusting
    /// ImageIO to use it: ImageIO may develop the whole RAW without saying so, which a phone can't do while scrolling.
    /// The Mac keeps ImageIO, timed there on real cards. nil sends the caller to ImageIO.
    private static func embedded(_ photo: Photo, maxPixel: Int) -> CGImage? {
        #if os(iOS)
        return photo.isRAW ? PhotoRenderer.embeddedPreview(photo.url, maxPixel: maxPixel) : nil
        #else
        return nil
        #endif
    }

    /// `always: false` → use the embedded preview when the file has one (fast path for RAW).
    /// `always: true` → develop the real pixels (slow path, used for 100% zoom).
    static func decode(_ url: URL, maxPixel: Int, always: Bool) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions(maxPixel: maxPixel, always: always) as CFDictionary)
    }

    /// Keyed on the file's change time too: a metadata edit that keeps the modified time and size (exiftool -P fixing
    /// a camera clock) still changes it, so the stored capture time is never trusted after such an edit.
    private func diskURL(for photo: Photo) -> URL {
        diskDir.appendingPathComponent(Self.diskName(for: photo))
    }

    static func diskName(for photo: Photo) -> String {
        var info = stat()
        let changed = stat(photo.url.path, &info) == 0 ? Int(info.st_ctimespec.tv_sec) : 0
        let raw = "\(photo.url.path)|\(photo.fileSize)|\(Int(photo.modified.timeIntervalSince1970))|\(changed)|\(Self.thumbPixels)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    private static func trimDiskCache(_ dir: URL, limit: Int64 = 2_000_000_000) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentAccessDateKey]) else { return }
        var entries = files.compactMap { url -> (URL, Int64, Date)? in
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentAccessDateKey]) else { return nil }
            return (url, Int64(v.fileSize ?? 0), v.contentAccessDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        entries.sort { $0.2 < $1.2 }
        for e in entries where total > limit * 3 / 4 {
            try? fm.removeItem(at: e.0)
            total -= e.1
        }
    }
}
