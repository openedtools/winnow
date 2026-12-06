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
    static let previewPixels = 4096

    private let thumbCache = NSCache<NSString, ImageBox>()
    private let previewCache = NSCache<NSString, ImageBox>()
    private let fullCache = NSCache<NSString, ImageBox>()

    private let scheduler = Scheduler(maxConcurrent: 6)
    private let fullScheduler = Scheduler(maxConcurrent: 1)
    private let metaScheduler = Scheduler(maxConcurrent: 3, qos: .utility)

    private var waiters: [String: [(CGImage?) -> Void]] = [:]
    private let waitLock = NSLock()
    private let diskDir: URL

    private init() {
        thumbCache.totalCostLimit = 220 * 1024 * 1024
        previewCache.totalCostLimit = 400 * 1024 * 1024
        fullCache.totalCostLimit = 700 * 1024 * 1024
        fullCache.countLimit = 3

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskDir = caches.appendingPathComponent("Winnow/thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        DispatchQueue.global(qos: .utility).async { [diskDir] in Self.trimDiskCache(diskDir) }
    }

    // MARK: - Thumbnails (grid)

    func cachedThumbnail(_ photo: Photo) -> CGImage? {
        thumbCache.object(forKey: photo.url.path as NSString)?.image
    }

    func loadThumbnail(_ photo: Photo, priority: Int, completion: @escaping (CGImage?) -> Void) {
        let key = "t|" + photo.url.path
        if let hit = thumbCache.object(forKey: photo.url.path as NSString) { completion(hit.image); return }
        enqueue(key: key, priority: priority, scheduler: scheduler, completion: completion) { [self] in
            let image = makeThumbnail(photo)
            if let image {
                thumbCache.setObject(ImageBox(image), forKey: photo.url.path as NSString, cost: ImageBox(image).cost)
            }
            return image
        }
    }

    // MARK: - Previews (loupe)

    func cachedPreview(_ photo: Photo) -> CGImage? {
        previewCache.object(forKey: photo.url.path as NSString)?.image
    }

    func loadPreview(_ photo: Photo, priority: Int, completion: @escaping (CGImage?) -> Void) {
        let key = "p|" + photo.url.path
        if let hit = previewCache.object(forKey: photo.url.path as NSString) { completion(hit.image); return }
        enqueue(key: key, priority: priority, scheduler: scheduler, completion: completion) { [self] in
            let image = Self.decode(photo.url, maxPixel: Self.previewPixels, always: false)
            if let image {
                previewCache.setObject(ImageBox(image), forKey: photo.url.path as NSString, cost: ImageBox(image).cost)
            }
            return image
        }
    }

    /// Drops queued preview jobs that aren't in `keep` (paths) — used while arrowing quickly.
    func cancelPreviews(except keep: Set<String>) {
        let removed = scheduler.cancel { $0.hasPrefix("p|") && !keep.contains(String($0.dropFirst(2))) }
        dropWaiters(removed)
    }

    // MARK: - Full resolution (100% zoom / focus check)

    func cachedFull(_ photo: Photo) -> CGImage? {
        fullCache.object(forKey: photo.url.path as NSString)?.image
    }

    func loadFull(_ photo: Photo, completion: @escaping (CGImage?) -> Void) {
        let key = "f|" + photo.url.path
        if let hit = fullCache.object(forKey: photo.url.path as NSString) { completion(hit.image); return }
        // Only the newest request matters — drop any older ones still waiting.
        let removed = fullScheduler.cancel { $0 != key }
        dropWaiters(removed)
        enqueue(key: key, priority: Priority.current, scheduler: fullScheduler, completion: completion) { [self] in
            let image = Self.decode(photo.url, maxPixel: 16000, always: true)
            if let image {
                fullCache.setObject(ImageBox(image), forKey: photo.url.path as NSString, cost: ImageBox(image).cost)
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
            return img
        }
        guard let img = Self.decode(photo.url, maxPixel: Self.thumbPixels, always: false) else { return nil }
        if let dest = CGImageDestinationCreateWithURL(cacheURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
            CGImageDestinationFinalize(dest)
        }
        return img
    }

    /// `always: false` → use the embedded preview when the file has one (fast path for RAW).
    /// `always: true` → develop the real pixels (slow path, used for 100% zoom).
    static func decode(_ url: URL, maxPixel: Int, always: Bool) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if always {
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        } else {
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
        }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    private func diskURL(for photo: Photo) -> URL {
        let raw = "\(photo.url.path)|\(photo.fileSize)|\(Int(photo.modified.timeIntervalSince1970))|\(Self.thumbPixels)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return diskDir.appendingPathComponent(name + ".jpg")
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
