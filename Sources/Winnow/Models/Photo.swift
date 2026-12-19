import Foundation
import CoreGraphics

/// What we remember about a photo's culling decision.
struct MarkState: Codable, Equatable {
    var label: Int?
    var rating: Int
    var rejected: Bool

    var isEmpty: Bool { label == nil && rating == 0 && !rejected }
}

struct Photo: Identifiable {
    /// Index into `Library.photos`. Stable until photos are deleted, when the list is re-packed.
    var id: Int
    let url: URL
    let name: String
    let stem: String
    let fileSize: Int64
    let modified: Date
    let isRAW: Bool

    /// Same-name JPEG/HEIC sitting next to a RAW (travels with it on export).
    var companions: [URL] = []
    /// Existing XMP sidecar, if any.
    var sidecar: URL?

    var captured: Date?
    /// Display-oriented pixel size; `.zero` until metadata has been read.
    var pixelSize: CGSize = .zero

    var label: ColorLabel?
    var rating = 0
    var rejected = false

    var fingerprint: String {
        "\(name)|\(fileSize)|\(Int(modified.timeIntervalSince1970))"
    }

    /// Which exact file this is: path, size and modified second. Unlike `id` (a position that shifts when photos
    /// are removed) it stays true across a wait, and unlike the path alone it tells two cards' DSC00001.ARW apart.
    var identity: String { "\(url.path)|\(fileSize)|\(Int(modified.timeIntervalSince1970))" }

    var sortDate: Date { captured ?? modified }

    var markState: MarkState {
        get { MarkState(label: label?.rawValue, rating: rating, rejected: rejected) }
        set {
            label = newValue.label.flatMap(ColorLabel.init(rawValue:))
            rating = newValue.rating
            rejected = newValue.rejected
        }
    }
}

enum FileKinds {
    static let raw: Set<String> = [
        "arw", "cr2", "cr3", "crw", "nef", "nrw", "dng", "raf", "orf", "rw2", "rwl",
        "pef", "srw", "3fr", "fff", "erf", "kdc", "dcr", "mrw", "mef", "mos", "iiq",
        "x3f", "srf", "sr2", "gpr", "raw",
    ]
    /// Ordinary images shown on their own (or as companions when a RAW has the same name).
    static let image: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"]
    /// Subset of `image` that counts as a RAW+JPEG companion.
    static let companionKinds: Set<String> = ["jpg", "jpeg", "heic", "heif"]

    static func isRAW(_ ext: String) -> Bool { raw.contains(ext.lowercased()) }
    static func isSupported(_ ext: String) -> Bool {
        let e = ext.lowercased()
        return raw.contains(e) || image.contains(e)
    }
}
