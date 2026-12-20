import Foundation
import ImageIO

/// Light metadata read during the background scan (sort order + real pixel size).
struct PhotoMeta {
    var captured: Date?
    var size: CGSize          // display-oriented
}

/// Everything the inspector and loupe HUD show.
struct ExifDetail {
    var make: String?
    var model: String?
    var lens: String?
    var focalLength: Double?
    var aperture: Double?
    var shutter: Double?
    var iso: Int?
    var exposureBias: Double?
    var captured: Date?
    var size: CGSize = .zero

    var camera: String? {
        let parts = [make, model].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        // "SONY ILCE-7M2" reads better than "SONY SONY ILCE-7M2"
        if parts.count == 2, parts[1].lowercased().hasPrefix(parts[0].lowercased()) { return parts[1] }
        return parts.joined(separator: " ")
    }

    var shutterText: String? {
        guard let s = shutter, s > 0 else { return nil }
        if s >= 1 { return String(format: "%g s", (s * 10).rounded() / 10) }
        return "1/\(Int((1 / s).rounded())) s"
    }

    var apertureText: String? { aperture.map { String(format: "ƒ/%.1f", $0) } }
    var focalText: String? { focalLength.map { String(format: "%g mm", $0.rounded()) } }
    var isoText: String? { iso.map { "ISO \($0)" } }
    var biasText: String? {
        guard let b = exposureBias, abs(b) > 0.01 else { return nil }
        return String(format: "%+.1f EV", b)
    }

    /// "1/250 s · ƒ/2.8 · ISO 400 · 50 mm"
    var summary: String {
        [shutterText, apertureText, isoText, focalText].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

enum ExifReader {
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    private static let lock = NSLock()

    static func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        lock.lock(); defer { lock.unlock() }
        return dateFormatter.date(from: s)
    }

    private static func properties(_ url: URL) -> [String: Any]? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [String: Any]
    }

    private static func displaySize(_ props: [String: Any]) -> CGSize {
        let w = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue ?? 0
        let orientation = (props[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func meta(_ url: URL) -> PhotoMeta? {
        guard let props = properties(url) else { return nil }
        return meta(from: props)
    }

    /// The capture time as the camera wrote it ("2023:04:01 10:22:13"), for storing beside a cached thumbnail: the
    /// same tag `meta(from:)` used, so a reset clock ("0000:00:00 00:00:00") doesn't sort differently once cached.
    static func capturedString(_ props: [String: Any]) -> String? {
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        return [exif?[kCGImagePropertyExifDateTimeOriginal as String], tiff?[kCGImagePropertyTIFFDateTime as String]]
            .compactMap { $0 as? String }
            .first { parseDate($0) != nil }
    }

    static func meta(from props: [String: Any]) -> PhotoMeta {
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let date = parseDate(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String)
            ?? parseDate(tiff?[kCGImagePropertyTIFFDateTime as String] as? String)
        return PhotoMeta(captured: date, size: displaySize(props))
    }

    static func detail(_ url: URL) -> ExifDetail? {
        guard let props = properties(url) else { return nil }
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]

        func num(_ key: CFString) -> Double? { (exif?[key as String] as? NSNumber)?.doubleValue }

        var d = ExifDetail()
        d.make = tiff?[kCGImagePropertyTIFFMake as String] as? String
        d.model = tiff?[kCGImagePropertyTIFFModel as String] as? String
        d.lens = exif?[kCGImagePropertyExifLensModel as String] as? String
        d.focalLength = num(kCGImagePropertyExifFocalLength)
        d.aperture = num(kCGImagePropertyExifFNumber)
        d.shutter = num(kCGImagePropertyExifExposureTime)
        d.exposureBias = num(kCGImagePropertyExifExposureBiasValue)
        if let isos = exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let first = isos.first {
            d.iso = first.intValue
        }
        d.captured = parseDate(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String)
            ?? parseDate(tiff?[kCGImagePropertyTIFFDateTime as String] as? String)
        d.size = displaySize(props)
        return d
    }
}
