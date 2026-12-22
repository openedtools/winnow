import Foundation
import ImageIO
import CoreGraphics
import CoreImage
import UniformTypeIdentifiers

/// Pictures made from a photo file: the embedded preview for looking, and a sized JPEG for copying.
enum PhotoRenderer {

    // MARK: Embedded preview

    /// The JPEG inside a RAW, turned upright and no larger than `maxPixel` on its long edge. Never develops the RAW:
    /// nil when the file carries no usable JPEG, and the caller decides what to do then.
    static func embeddedPreview(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let preview = RawPreview.extract(url) else { return nil }
        return picture(preview, maxPixel: maxPixel)
    }

    private static func picture(_ preview: RawPreview.Preview, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(preview.jpeg as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            // The RAW says which way is up. The JPEG inside may repeat it or not, so it is not asked.
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,      // not the tiny EXIF thumbnail inside the JPEG
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return preview.orientation == 1 ? image : upright(image, orientation: preview.orientation)
    }

    /// Redraws `image` turned and mirrored as EXIF `orientation` (1 to 8) says.
    static func upright(_ image: CGImage, orientation: Int) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let turned = (5...8).contains(orientation)
        guard let ctx = canvas(width: turned ? image.height : image.width, height: turned ? image.width : image.height,
                               space: image.colorSpace) else { return nil }
        // Core Graphics counts up from the bottom left; each matrix places the stored picture on the upright canvas.
        let t: CGAffineTransform
        switch orientation {
        case 2: t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: t = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: t = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case 6: t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 7: t = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        default: t = .identity
        }
        ctx.concatenate(t)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private static func canvas(width: Int, height: Int, space: CGColorSpace?) -> CGContext? {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let rgb = space.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? sRGB
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    // MARK: Developed RAW

    /// The photo's own pixels, upright, no larger than `maxPixel`: a RAW is developed, anything else is decoded. Slow.
    /// On iOS, ImageIO answers a request to develop a RAW with the small JPEG inside it and says nothing, so Core
    /// Image does it there.
    static func fullPicture(_ url: URL, isRAW: Bool, maxPixel: Int) -> CGImage? {
        #if os(iOS)
        if isRAW { return develop(url, maxPixel: maxPixel) }
        #endif
        return ImagePipeline.decode(url, maxPixel: maxPixel, always: true)
    }

    private static let developer = CIContext(options: [.cacheIntermediates: false])

    static func develop(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let raw = CIRAWFilter(imageURL: url) else { return nil }
        let edge = max(raw.nativeSize.width, raw.nativeSize.height)
        guard edge > 0 else { return nil }
        raw.scaleFactor = Float(min(1, CGFloat(maxPixel) / edge))
        guard let picture = raw.outputImage, !picture.extent.isInfinite, !picture.extent.isEmpty else { return nil }
        // iOS refuses graphics work from an app that isn't in front, which looks like a RAW that can't be developed.
        // So wait until it is, and try again if it left halfway.
        while true {
            let visit = Foreground.shared.waitUntilInFront()
            let image = developer.createCGImage(picture, from: picture.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
            if image != nil || Foreground.shared.waitUntilInFront() == visit { return image }
        }
    }

    // MARK: Sized JPEG

    struct Sized {
        let data: Data
        /// Less than was asked for, because this system can't develop this camera's RAW and the preview inside is small.
        let isSmaller: Bool
    }

    /// The photo as JPEG bytes, `longEdge` pixels on its longer side (nil = as large as the photo is). Never enlarges.
    /// Keeps the capture details; the picture is stored upright, in sRGB, so it looks the same everywhere.
    ///
    /// Uses the first of these that is big enough: the JPEG the camera saved beside the RAW, the preview inside
    /// the RAW (quick), the RAW itself, developed (slow).
    static func jpeg(of photo: Photo, longEdge: Int?) -> Sized? {
        let source = CGImageSourceCreateWithURL(photo.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        let props = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [String: Any] }
        let size = fullSize(of: photo, props: props)
        let photoEdge = Int(max(size.width, size.height))
        let wanted = min(longEdge ?? .max, photoEdge > 0 ? photoEdge : .max)

        guard let (image, isSmaller) = pixels(of: photo, size: size, wanted: wanted), let flat = sRGB(image, longEdge: wanted) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, flat, details(from: props) as CFDictionary)
        return CGImageDestinationFinalize(dest) ? Sized(data: out as Data, isSmaller: isSmaller) : nil
    }

    /// The upright size of the photo itself; zero when unknown. On iOS, ImageIO gives the size of the small JPEG inside
    /// a RAW as if it were the RAW's, which would make every size asked for look like "already as large as it gets".
    private static func fullSize(of photo: Photo, props: [String: Any]?) -> CGSize {
        #if os(iOS)
        if photo.isRAW { return CIRAWFilter(imageURL: photo.url)?.outputImage?.extent.size ?? .zero }
        #endif
        return props.map { ExifReader.meta(from: $0).size } ?? .zero
    }

    private static func pixels(of photo: Photo, size: CGSize, wanted: Int) -> (CGImage, isSmaller: Bool)? {
        // A little extra, so trimming a camera's black bars still leaves the size asked for.
        let cap = min(wanted, 30_000) * 51 / 50
        guard photo.isRAW else { return ImagePipeline.decode(photo.url, maxPixel: cap, always: true).map { ($0, false) } }

        for pair in photo.companions {
            if let image = ImagePipeline.decode(pair, maxPixel: cap, always: true),
               let fitted = matching(image, size: size), isEnough(fitted, wanted) { return (fitted, false) }
        }
        // Measured before it is decoded: most previews are either plenty or far too small.
        let preview = RawPreview.extract(photo.url)
        if let preview, isEnough(max(preview.width, preview.height), wanted),
           let image = picture(preview, maxPixel: cap), let fitted = matching(image, size: size) { return (fitted, false) }
        // Measured, never assumed: a decoder that can't develop this RAW may answer with the small preview instead.
        if let developed = fullPicture(photo.url, isRAW: true, maxPixel: cap) {
            return (developed, wanted != .max && !isEnough(developed, wanted))
        }
        return preview.flatMap { picture($0, maxPixel: cap) }.map { ($0, true) }
    }

    /// Within 2% counts: cameras trim a few pixels off the edges of the JPEGs they make.
    private static func isEnough(_ image: CGImage, _ wanted: Int) -> Bool { isEnough(max(image.width, image.height), wanted) }
    private static func isEnough(_ edge: Int, _ wanted: Int) -> Bool { wanted != .max && Double(edge) >= Double(wanted) * 0.98 }

    /// Some cameras pad the preview with thin black bars to reach a round size (1616 x 1080 for a 3:2 photo). Trims
    /// them off. nil when the shape is really different, such as a 16:9 JPEG beside a 3:2 RAW.
    static func matching(_ image: CGImage, size: CGSize) -> CGImage? {
        guard size.width > 0, size.height > 0 else { return image }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let ratio = (w / h) / (size.width / size.height)
        if abs(ratio - 1) < 0.001 { return image }
        guard abs(ratio - 1) < 0.02 else { return nil }
        let cw = ratio > 1 ? (h * size.width / size.height).rounded() : w
        let ch = ratio > 1 ? h : (w * size.height / size.width).rounded()
        return image.cropping(to: CGRect(x: ((w - cw) / 2).rounded(), y: ((h - ch) / 2).rounded(), width: cw, height: ch))
    }

    private static func sRGB(_ image: CGImage, longEdge: Int) -> CGImage? {
        let scale = min(1, Double(longEdge) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let ctx = canvas(width: width, height: height, space: nil) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// Camera, lens, exposure, time, place and copyright. Orientation is always 1: the pixels are already upright.
    private static func details(from props: [String: Any]?) -> [CFString: Any] {
        var out: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.9,
            kCGImagePropertyOrientation: 1,
        ]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let value = props?[key as String] { out[key] = value }
        }
        var tiff = props?[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        out[kCGImagePropertyTIFFDictionary] = tiff
        return out
    }
}

/// Whether the app is in front. The iPhone and iPad app keeps it up to date; on a Mac it always is.
final class Foreground {
    static let shared = Foreground()
    private let changed = NSCondition()
    private var inFront = true
    private var visits = 0

    func set(_ now: Bool) {
        changed.lock(); defer { changed.unlock() }
        guard now != inFront else { return }
        inFront = now
        if now { visits += 1; changed.broadcast() }
    }

    /// Blocks a background thread until the app is in front. The number changes each time it has been away.
    func waitUntilInFront() -> Int {
        changed.lock(); defer { changed.unlock() }
        while !inFront { changed.wait() }
        return visits
    }
}
