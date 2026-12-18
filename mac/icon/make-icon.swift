// Draws the MacKVM app icon and writes AppIcon.icns next to this script.
// Run: swift mac/icon/make-icon.swift   (needs iconutil, which ships with macOS)
import AppKit

let S: CGFloat = 1024

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fillGradient(_ ctx: CGContext, _ path: CGPath, _ top: UInt32, _ bottom: UInt32, _ r: CGRect) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(top), color(bottom)] as CFArray,
                       locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
    ctx.restoreGState()
}

func draw(_ ctx: CGContext) {
    // Background tile: macOS-style rounded square with a soft shadow (824pt on a 1024 canvas).
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = rounded(tile, 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(0x2B3A8F))
    ctx.fillPath()
    ctx.restoreGState()
    fillGradient(ctx, tilePath, 0x5B7CFA, 0x23307A, tile)

    // Monitor bezel.
    let bezel = CGRect(x: 222, y: 420, width: 580, height: 370)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: color(0x0B1033, 0.45))
    ctx.addPath(rounded(bezel, 38))
    ctx.setFillColor(color(0xF4F6FB))
    ctx.fillPath()
    ctx.restoreGState()

    // Screen, split diagonally: Mac (light, windows) on the left, Linux (dark, terminal) on the right.
    let screen = bezel.insetBy(dx: 24, dy: 24)
    let screenPath = rounded(screen, 18)
    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()
    fillGradient(ctx, screenPath, 0xDCE6FF, 0xB9C9F5, screen)
    ctx.setFillColor(color(0xFFFFFF, 0.75))
    ctx.fill(CGRect(x: screen.minX, y: screen.maxY - 20, width: screen.width, height: 20))

    let split = CGMutablePath()
    split.move(to: CGPoint(x: screen.midX + 70, y: screen.maxY))
    split.addLine(to: CGPoint(x: screen.maxX, y: screen.maxY))
    split.addLine(to: CGPoint(x: screen.maxX, y: screen.minY))
    split.addLine(to: CGPoint(x: screen.midX - 70, y: screen.minY))
    split.closeSubpath()
    fillGradient(ctx, split, 0x1E2433, 0x111522, screen)

    // Mac side: two windows.
    ctx.addPath(rounded(CGRect(x: screen.minX + 26, y: screen.minY + 140, width: 130, height: 100), 12))
    ctx.setFillColor(color(0xFFFFFF, 0.95))
    ctx.fillPath()
    ctx.addPath(rounded(CGRect(x: screen.minX + 56, y: screen.minY + 50, width: 130, height: 100), 12))
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    for (i, c) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
        ctx.setFillColor(color(UInt32(c)))
        ctx.fillEllipse(in: CGRect(x: screen.minX + 70 + CGFloat(i) * 20, y: screen.minY + 128, width: 12, height: 12))
    }

    // Linux side: a terminal prompt.
    let prompt = NSAttributedString(string: ">_", attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 92, weight: .bold),
        .foregroundColor: NSColor(srgbRed: 0.33, green: 0.93, blue: 0.55, alpha: 1),
    ])
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    prompt.draw(at: CGPoint(x: screen.maxX - 170, y: screen.maxY - 150))
    NSGraphicsContext.restoreGraphicsState()
    ctx.restoreGState()

    // Stand.
    ctx.setFillColor(color(0xDDE3F0))
    ctx.fill(CGRect(x: 472, y: 360, width: 80, height: 62))
    ctx.addPath(rounded(CGRect(x: 382, y: 340, width: 260, height: 28), 14))
    ctx.setFillColor(color(0xF4F6FB))
    ctx.fillPath()

    // Swap badge in the middle of the screen.
    let c = CGPoint(x: screen.midX, y: screen.midY)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: color(0x000000, 0.35))
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillEllipse(in: CGRect(x: c.x - 74, y: c.y - 74, width: 148, height: 148))
    ctx.restoreGState()
    ctx.setStrokeColor(color(0x3B57E0))
    ctx.setFillColor(color(0x3B57E0))
    ctx.setLineWidth(15)
    ctx.setLineCap(.round)
    func arrow(y: CGFloat, right: Bool) {
        let (from, to) = right ? (c.x - 42, c.x + 30) : (c.x + 42, c.x - 30)
        ctx.move(to: CGPoint(x: from, y: y))
        ctx.addLine(to: CGPoint(x: to, y: y))
        ctx.strokePath()
        let tip = right ? c.x + 50 : c.x - 50
        let back = right ? tip - 30 : tip + 30
        ctx.move(to: CGPoint(x: tip, y: y))
        ctx.addLine(to: CGPoint(x: back, y: y + 22))
        ctx.addLine(to: CGPoint(x: back, y: y - 22))
        ctx.closePath()
        ctx.fillPath()
    }
    arrow(y: c.y + 22, right: true)
    arrow(y: c.y - 22, right: false)

    // Keyboard.
    let kb = CGRect(x: 252, y: 156, width: 520, height: 144)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: color(0x0B1033, 0.4))
    ctx.addPath(rounded(kb, 26))
    ctx.setFillColor(color(0xF4F6FB))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.setFillColor(color(0xC5CEE6))
    let cols = 10, gap: CGFloat = 9
    let keyW = (kb.width - 40 - gap * CGFloat(cols - 1)) / CGFloat(cols)
    for row in 0..<2 {
        let y = kb.maxY - 16 - 30 - CGFloat(row) * 39
        for col in 0..<cols {
            let x = kb.minX + 20 + CGFloat(col) * (keyW + gap)
            ctx.addPath(rounded(CGRect(x: x, y: y, width: keyW, height: 30), 7))
        }
    }
    ctx.fillPath()
    ctx.addPath(rounded(CGRect(x: kb.minX + 20 + 2 * (keyW + gap), y: kb.minY + 16, width: 6 * keyW + 5 * gap, height: 30), 7))
    ctx.setFillColor(color(0x5B7CFA))
    ctx.fillPath()
}

func png(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(px) / S, y: CGFloat(px) / S)
    draw(ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try png(1024).write(to: dir.appendingPathComponent("AppIcon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", dir.appendingPathComponent("AppIcon.icns").path]
try p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote \(dir.path)/AppIcon.icns" : "iconutil failed")
