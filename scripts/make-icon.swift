#!/usr/bin/env swift
// Builds every Winnow icon from one drawing, Resources/icon-art.png (1024 px, transparent: a hand-cut
// Polaroid of a sunset with a red label taped to its corner).
//   swift scripts/make-icon.swift
// Writes:
//   Resources/AppIcon.icns                    macOS: the drawing on a dark rounded tile. macOS 26 puts icons
//                                             that aren't a rounded square into a gray box, so the Mac gets a tile.
//   windows/src/Winnow.App/Assets/Winnow.ico  Windows: the drawing alone, transparent, 16 to 256 px.
//   docs/icon.png                             README: the Mac icon.
//   site/img/icon.webp, site/favicon.png      website: the drawing alone (webp needs `cwebp`, from Homebrew's webp).
import AppKit

let artURL = URL(fileURLWithPath: "Resources/icon-art.png")
guard let art = NSImage(contentsOf: artURL) else { fatalError("missing \(artURL.path)") }

// Where the Polaroid's paper sits in the 1024 px drawing (measured once; the tape sticks out past it).
// The tile is centered on the paper, not on the paper plus tape, so the photo looks centered.
let paper = CGRect(x: 99, y: 166, width: 784, height: 774)   // top-left origin, like the PNG
let paperShare: CGFloat = 0.62                              // paper width as a share of the tile's width
let tileColor = NSColor(srgbRed: 0x1B / 255.0, green: 0x1E / 255.0, blue: 0x24 / 255.0, alpha: 1)

func png(size: Int, draw: (CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    ctx.imageInterpolation = .high
    NSGraphicsContext.current = ctx
    draw(CGFloat(size))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// The drawing alone, filling the square as drawn.
func plain(_ size: Int) -> Data {
    png(size: size) { s in art.draw(in: NSRect(x: 0, y: 0, width: s, height: s)) }
}

/// The macOS icon: a rounded tile on Apple's grid (824/1024) with the Polaroid centered on it.
func mac(_ size: Int) -> Data {
    png(size: size) { s in
        let inset = s * 100 / 1024
        let tile = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        tileColor.setFill()
        NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225).fill()
        let scale = paperShare * tile.width / paper.width           // art px → icon px
        let side = 1024 * scale
        let paperMidX = paper.midX * scale, paperMidYFromTop = paper.midY * scale
        let origin = NSPoint(x: s / 2 - paperMidX, y: s / 2 - (side - paperMidYFromTop))
        art.draw(in: NSRect(origin: origin, size: NSSize(width: side, height: side)))
    }
}

let fm = FileManager.default
func write(_ data: Data, _ path: String) { try! data.write(to: URL(fileURLWithPath: path)); print("✓ \(path)") }

// macOS .icns through an .iconset and iconutil.
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Winnow.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! mac(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! mac(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try! iconutil.run(); iconutil.waitUntilExit()
precondition(iconutil.terminationStatus == 0, "iconutil failed")
print("✓ Resources/AppIcon.icns")
write(mac(512), "docs/icon.png")

// Windows .ico: PNG-compressed entries (Vista and later read them), largest last is not required.
let icoSizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
let images = icoSizes.map(plain)
var ico = Data()
func le16(_ v: Int) { ico.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
func le32(_ v: Int) { for i in 0..<4 { ico.append(UInt8((v >> (8 * i)) & 0xFF)) } }
le16(0); le16(1); le16(icoSizes.count)
var offset = 6 + 16 * icoSizes.count
for (size, data) in zip(icoSizes, images) {
    ico.append(UInt8(size >= 256 ? 0 : size)); ico.append(UInt8(size >= 256 ? 0 : size))
    ico.append(0); ico.append(0); le16(1); le16(32); le32(data.count); le32(offset)
    offset += data.count
}
for data in images { ico.append(data) }
write(ico, "windows/src/Winnow.App/Assets/Winnow.ico")

// Website.
write(plain(64), "site/favicon.png")
let tmpPNG = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("winnow-icon-512.png")
try! plain(512).write(to: tmpPNG)
let cwebp = ["/opt/homebrew/bin/cwebp", "/usr/local/bin/cwebp"].first { fm.fileExists(atPath: $0) }
if let cwebp {
    let p = Process(); p.executableURL = URL(fileURLWithPath: cwebp)
    p.arguments = ["-quiet", "-q", "90", tmpPNG.path, "-o", "site/img/icon.webp"]
    try! p.run(); p.waitUntilExit(); print("✓ site/img/icon.webp")
} else {
    print("! cwebp not found: site/img/icon.webp not updated (brew install webp)")
}
