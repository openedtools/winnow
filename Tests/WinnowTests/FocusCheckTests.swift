import CoreGraphics
import ImageIO
import XCTest
@testable import Winnow

final class FocusCheckTests: XCTestCase {
    /// Leaves of light and dark on a gray sky, softened by averaging `blur` pixels each way.
    private func scene(blur: Int, moved: Int = 0, gain: Double = 1) -> CGImage {
        let w = 640, h = 420
        func tone(_ x: Int, _ y: Int) -> Double {
            guard y > h / 2 else { return 120 }
            let n = UInt32(truncatingIfNeeded: ((x + moved) / 3) &* 73_856_093 ^ (y / 3) &* 19_349_663)
            return Double((n &* 2_654_435_761) >> 24) * 0.6 + 40
        }
        var bytes = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            var sum = 0.0, n = 0.0
            for dy in -blur...blur { for dx in -blur...blur { sum += tone(x + dx, y + dy); n += 1 } }
            bytes[y * w + x] = UInt8(min(255, sum / n * gain))
        } }
        return CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                         bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!
    }

    func testFindsTheSharpShotsAmongBlurredOnesWhateverTheFramingAndBrightness() {
        let shots = [scene(blur: 2), scene(blur: 0), scene(blur: 1), scene(blur: 0, moved: 9, gain: 1.15)]
        XCTAssertEqual(FocusCheck.sharpest(shots.map(FocusCheck.score)), [1, 3])
    }

    func testSaysNothingWhenTheShotsAreAboutTheSame() {
        XCTAssertEqual(FocusCheck.sharpest([0.9, 1.0, 1.1]), [])
        XCTAssertEqual(FocusCheck.sharpest([]), [])
        XCTAssertEqual(FocusCheck.sharpest([nil, nil]), [])
        XCTAssertEqual(FocusCheck.sharpest([nil, 1.0]), [], "one measured shot has nothing to be compared with")
    }

    func testABlackFrameHasNoScore() {
        XCTAssertNil(FocusCheck.score(scene(blur: 0, gain: 0)))
    }

    @MainActor func testBurstFocusReadsTheFilesAndRemembersShotsByFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("focus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (n, blur) in [2, 0, 2].enumerated() {
            let d = CGImageDestinationCreateWithURL(dir.appendingPathComponent("DSC0000\(n).JPG") as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(d, scene(blur: blur), nil)
            XCTAssertTrue(CGImageDestinationFinalize(d))
        }
        let photos = FolderScanner.scan(dir, recursive: false).sorted { $0.name < $1.name }
        let focus = BurstFocus()
        await focus.measure(photos)
        XCTAssertEqual(focus.sharp, [photos[1].stamp])
        await focus.measure([photos[0], photos[2]])
        XCTAssertEqual(focus.sharp, [], "the sharp one is gone, and the other two are the same")
    }
}
