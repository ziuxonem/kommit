// Draws the Kommit app icon: writes Resources/AppIcon.icns and pics/icon.png (for the README).
// Usage: swift scripts/make_icon.swift   (run from the repo root)
import AppKit

// The diff in miniature: two panes side by side, removed lines (red) on the left, added lines
// (green) on the right, aligned row by row, and a check mark for Accept Hunk.
func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: size / 1024, y: size / 1024)   // draw on a 1024 grid (y grows upward)
    let space = CGColorSpaceCreateDeviceRGB()

    func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }
    func stroke(_ path: CGPath, _ c: CGColor, width: CGFloat = 44, dash: [CGFloat] = []) {
        ctx.saveGState()
        ctx.addPath(path); ctx.setStrokeColor(c); ctx.setLineWidth(width); ctx.setLineCap(.round)
        if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash) }
        ctx.strokePath()
        ctx.restoreGState()
    }
    func node(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ c: CGColor, hollow: Bool = false) {
        let r = CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s)
        let p = CGPath(roundedRect: r, cornerWidth: s * 0.24, cornerHeight: s * 0.24, transform: nil)
        if hollow {
            stroke(CGPath(roundedRect: r.insetBy(dx: 14, dy: 14), cornerWidth: s * 0.18, cornerHeight: s * 0.18,
                          transform: nil), c, width: 28)
        } else {
            ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath()
        }
    }

    // Background tile (macOS icon grid: 824pt body, ~185pt corner radius), soft shadow.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(tile); ctx.setFillColor(rgb(0)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let bg = CGGradient(colorsSpace: space, colors: [rgb(0x3B5BDB), rgb(0x1B2A6B)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

    // Two panes.
    let paneW: CGFloat = 300, paneH: CGFloat = 520, paneY: CGFloat = 270, gap: CGFloat = 32
    let leftX = 512 - gap / 2 - paneW, rightX = 512 + gap / 2
    for x in [leftX, rightX] {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: rgb(0x000000, 0.25))
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: paneY, width: paneW, height: paneH),
                           cornerWidth: 36, cornerHeight: 36, transform: nil))
        ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
        ctx.restoreGState()
    }

    // Rows: (kind, left width, right width). kind 0 = context, 1 = changed.
    let rows: [(Int, CGFloat, CGFloat)] = [(0, 190, 190), (1, 150, 210), (1, 210, 170), (0, 120, 120), (0, 170, 170)]
    let red = rgb(0xF0506E), green = rgb(0x22B573), grey = rgb(0xC9CEDA)
    for (i, r) in rows.enumerated() {
        let y = paneY + paneH - 92 - CGFloat(i) * 88
        if r.0 == 1 {   // tinted band across each pane
            ctx.setFillColor(rgb(0xF0506E, 0.16)); ctx.fill(CGRect(x: leftX, y: y - 28, width: paneW, height: 88))
            ctx.setFillColor(rgb(0x22B573, 0.18)); ctx.fill(CGRect(x: rightX, y: y - 28, width: paneW, height: 88))
        }
        for (x, w, c) in [(leftX, r.1, r.0 == 1 ? red : grey), (rightX, r.2, r.0 == 1 ? green : grey)] {
            ctx.addPath(CGPath(roundedRect: CGRect(x: x + 42, y: y, width: w, height: 32),
                               cornerWidth: 16, cornerHeight: 16, transform: nil))
            ctx.setFillColor(c); ctx.fillPath()
        }
    }

    // Accept: a green check badge over the bottom of the right pane.
    let c = CGPoint(x: rightX + paneW - 40, y: paneY + 20), rad: CGFloat = 108
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: rgb(0x000000, 0.3))
    ctx.addEllipse(in: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
    ctx.setFillColor(green); ctx.fillPath()
    ctx.restoreGState()
    ctx.setStrokeColor(rgb(0xFFFFFF)); ctx.setLineWidth(30); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: c.x - 50, y: c.y + 2))
    ctx.addLine(to: CGPoint(x: c.x - 14, y: c.y - 36))
    ctx.addLine(to: CGPoint(x: c.x + 54, y: c.y + 42))
    ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = drawIcon(size: CGFloat(base * scale)).representation(using: .png, properties: [:])!
        try png.write(to: iconset.appendingPathComponent(name))
    }
}
try fm.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
try fm.createDirectory(atPath: "pics", withIntermediateDirectories: true)
try drawIcon(size: 512).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: "pics/icon.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
