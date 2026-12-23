import CoreGraphics
import Foundation
import Observation

/// Which shots of a burst are the sharpest. A hint for the person choosing: it never marks a photo.
///
/// Only shots of the same scene can be compared, so a score means nothing by itself.
enum FocusCheck {
    /// Sees a small miss in focus, and is close to the picture many RAW files carry. All shots are measured at one size.
    static let pixels = 2048
    /// A longer burst is a timelapse, where "the sharpest" is no use and measuring takes minutes.
    static let longest = 60

    /// How much fine detail the sharpest parts of the picture hold, compared with its contrast. Looking only at the best
    /// parts lets a soft background count for nothing. nil when there is nothing to measure, such as a black frame.
    static func score(_ image: CGImage) -> Double? {
        let w = image.width, h = image.height, tile = 32
        guard w >= tile * 4, h >= tile * 4 else { return nil }
        var gray = [UInt8](repeating: 0, count: w * h)
        let drawn = gray.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        var tiles: [Double] = []
        tiles.reserveCapacity((w / tile) * (h / tile))
        var sum = 0.0, squares = 0.0, count = 0.0
        gray.withUnsafeBufferPointer { p in
            for ty in stride(from: 1, to: h - tile, by: tile) {
                for tx in stride(from: 1, to: w - tile, by: tile) {
                    var detail = 0, light = 0, light2 = 0
                    for y in ty..<(ty + tile) {
                        let row = y * w
                        for i in (row + tx)..<(row + tx + tile) {
                            let v = Int(p[i])
                            let edge = 4 * v - Int(p[i - 1]) - Int(p[i + 1]) - Int(p[i - w]) - Int(p[i + w])
                            detail += edge * edge; light += v; light2 += v * v
                        }
                    }
                    tiles.append(Double(detail))
                    sum += Double(light); squares += Double(light2); count += Double(tile * tile)
                }
            }
        }
        let contrast = squares / count - (sum / count) * (sum / count)
        guard contrast > 4 else { return nil }
        tiles.sort(by: >)
        let best = tiles.prefix(max(1, tiles.count / 10))
        // Grain looks like detail, but it is everywhere: what the smoothest parts show is taken off.
        let grain = tiles[tiles.count * 95 / 100]
        return max(0, best.reduce(0, +) / Double(best.count) - grain) / Double(tile * tile) / contrast
    }

    /// The places of the shots that are clearly sharper than the rest. Empty when they are all about the same, and any of
    /// them will do. Moving the frame or a brighter exposure changes a score by up to half; the smallest blur worth
    /// seeing halves it.
    static func sharpest(_ scores: [Double?]) -> Set<Int> {
        guard let top = scores.compactMap({ $0 }).max(), top > 0 else { return [] }
        let sharp = scores.indices.filter { (scores[$0] ?? 0) * 1.6 >= top }
        return sharp.count == scores.compactMap({ $0 }).count ? [] : Set(sharp)
    }
}

/// The sharp shots of the burst on screen. Kept by file, not by place in the list, which moves when photos are deleted.
@MainActor @Observable
final class BurstFocus {
    private var scores: [PhotoStamp: Double?] = [:]
    /// Empty until every shot is measured, so the hint never jumps from shot to shot.
    private(set) var sharp: Set<PhotoStamp> = []

    /// Measures one shot at a time, behind whatever is being drawn. Stops when the task is cancelled: another burst.
    func measure(_ shots: [Photo]) async {
        sharp = []
        guard shots.count <= FocusCheck.longest else { return }
        let stamps = shots.map(\.stamp)
        for (photo, stamp) in zip(shots, stamps) where scores[stamp] == nil {
            let score = await Task.detached(priority: .utility) { autoreleasepool { ImagePipeline.focusPicture(photo).flatMap(FocusCheck.score) } }.value
            guard !Task.isCancelled else { return }
            scores[stamp] = .some(score)
        }
        sharp = Set(FocusCheck.sharpest(stamps.map { scores[$0] ?? nil }).map { stamps[$0] })
    }
}
