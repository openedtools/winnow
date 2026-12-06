#!/usr/bin/env swift
// Draws the Winnow app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
import AppKit

func render(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: s, height: s)
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    // macOS icon grid: artwork sits inside an ~824/1024 rounded square.
    let inset = s * 0.098
    let tile = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)

    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                 color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); tilePath.fill()
    cg.restoreGState()

    // Background gradient: deep slate.
    cg.saveGState()
    tilePath.addClip()
    let bg = NSGradient(colors: [NSColor(srgbRed: 0.20, green: 0.23, blue: 0.29, alpha: 1),
                                 NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1)])!
    bg.draw(in: tile, angle: -90)

    // Photo card.
    let cardW = tile.width * 0.60, cardH = tile.width * 0.46
    let card = CGRect(x: tile.midX - cardW / 2, y: tile.midY - cardH / 2 - tile.height * 0.02, width: cardW, height: cardH)
    let cardPath = NSBezierPath(roundedRect: card, xRadius: card.width * 0.07, yRadius: card.width * 0.07)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.035,
                 color: NSColor.black.withAlphaComponent(0.5).cgColor)
    NSColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill(); cardPath.fill()
    cg.restoreGState()

    // Picture area inside the card (sky + hills).
    let pad = card.width * 0.055
    let pic = card.insetBy(dx: pad, dy: pad)
    let picPath = NSBezierPath(roundedRect: pic, xRadius: pic.width * 0.04, yRadius: pic.width * 0.04)
    cg.saveGState()
    picPath.addClip()
    NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.78, blue: 0.52, alpha: 1),
                        NSColor(srgbRed: 0.93, green: 0.45, blue: 0.40, alpha: 1)])!.draw(in: pic, angle: -90)
    // Sun
    NSColor(srgbRed: 1.0, green: 0.95, blue: 0.80, alpha: 0.95).setFill()
    let sunR = pic.width * 0.09
    NSBezierPath(ovalIn: CGRect(x: pic.minX + pic.width * 0.66, y: pic.minY + pic.height * 0.55, width: sunR * 2, height: sunR * 2)).fill()
    // Back hill
    let back = NSBezierPath()
    back.move(to: CGPoint(x: pic.minX, y: pic.minY + pic.height * 0.20))
    back.curve(to: CGPoint(x: pic.minX + pic.width * 0.55, y: pic.minY + pic.height * 0.34),
               controlPoint1: CGPoint(x: pic.minX + pic.width * 0.14, y: pic.minY + pic.height * 0.50),
               controlPoint2: CGPoint(x: pic.minX + pic.width * 0.36, y: pic.minY + pic.height * 0.46))
    back.curve(to: CGPoint(x: pic.maxX, y: pic.minY + pic.height * 0.22),
               controlPoint1: CGPoint(x: pic.minX + pic.width * 0.72, y: pic.minY + pic.height * 0.24),
               controlPoint2: CGPoint(x: pic.minX + pic.width * 0.88, y: pic.minY + pic.height * 0.34))
    back.line(to: CGPoint(x: pic.maxX, y: pic.minY)); back.line(to: CGPoint(x: pic.minX, y: pic.minY)); back.close()
    NSColor(srgbRed: 0.45, green: 0.27, blue: 0.40, alpha: 1).setFill(); back.fill()
    // Front hill
    let front = NSBezierPath()
    front.move(to: CGPoint(x: pic.minX, y: pic.minY + pic.height * 0.10))
    front.curve(to: CGPoint(x: pic.maxX, y: pic.minY + pic.height * 0.12),
                controlPoint1: CGPoint(x: pic.minX + pic.width * 0.30, y: pic.minY + pic.height * 0.34),
                controlPoint2: CGPoint(x: pic.minX + pic.width * 0.70, y: pic.minY - pic.height * 0.02))
    front.line(to: CGPoint(x: pic.maxX, y: pic.minY)); front.line(to: CGPoint(x: pic.minX, y: pic.minY)); front.close()
    NSColor(srgbRed: 0.22, green: 0.15, blue: 0.27, alpha: 1).setFill(); front.fill()
    cg.restoreGState()

    // Color-label chip, top-right, overlapping the card edge — the whole point of the app.
    let chipR = tile.width * 0.105
    let chipCenter = CGPoint(x: card.maxX - chipR * 0.2, y: card.maxY - chipR * 0.1)
    let chip = CGRect(x: chipCenter.x - chipR, y: chipCenter.y - chipR, width: chipR * 2, height: chipR * 2)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.02,
                 color: NSColor.black.withAlphaComponent(0.45).cgColor)
    NSColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill()
    NSBezierPath(ovalIn: chip.insetBy(dx: -chipR * 0.16, dy: -chipR * 0.16)).fill()
    cg.restoreGState()
    NSColor(srgbRed: 0.93, green: 0.27, blue: 0.27, alpha: 1).setFill()
    NSBezierPath(ovalIn: chip).fill()

    // Subtle top highlight on the tile.
    let hl = NSGradient(colors: [NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0)])!
    hl.draw(in: CGRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    cg.restoreGState()

    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Winnow-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let out = root.appendingPathComponent("Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
try render(size: 1024).write(to: root.appendingPathComponent("docs/icon.png"))
print(p.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
