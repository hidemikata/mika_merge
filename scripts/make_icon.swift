import AppKit

// usage: swift make_icon.swift <output.iconset>
let outDir = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024

    let bg = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s),
                          xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(calibratedRed: 0.16, green: 0.27, blue: 0.58, alpha: 1),
               ending: NSColor(calibratedRed: 0.08, green: 0.60, blue: 0.68, alpha: 1))!.draw(in: bg, angle: -60)

    let rowY: (Int) -> CGFloat = { i in (680 - CGFloat(i) * 62) * s }
    // 中央の連結帯
    let band = NSBezierPath()
    band.move(to: NSPoint(x: 460 * s, y: rowY(2) + 36 * s))
    band.curve(to: NSPoint(x: 564 * s, y: rowY(1) + 36 * s), controlPoint1: NSPoint(x: 512 * s, y: rowY(2) + 36 * s),
               controlPoint2: NSPoint(x: 512 * s, y: rowY(1) + 36 * s))
    band.line(to: NSPoint(x: 564 * s, y: rowY(4) - 14 * s))
    band.curve(to: NSPoint(x: 460 * s, y: rowY(3) - 14 * s), controlPoint1: NSPoint(x: 512 * s, y: rowY(4) - 14 * s),
               controlPoint2: NSPoint(x: 512 * s, y: rowY(3) - 14 * s))
    band.close()
    NSColor(calibratedRed: 1, green: 0.78, blue: 0.3, alpha: 0.85).setFill()
    band.fill()

    func page(_ x: CGFloat, _ hl: NSColor, _ rows: [Int]) {
        let r = NSRect(x: x * s, y: 210 * s, width: 300 * s, height: 560 * s)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.3)
        sh.shadowBlurRadius = 18 * s
        sh.shadowOffset = NSSize(width: 0, height: -8 * s)
        sh.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: r, xRadius: 26 * s, yRadius: 26 * s).fill()
        NSGraphicsContext.restoreGraphicsState()
        for i in 0..<8 {
            let y = rowY(i)
            if rows.contains(i) {
                hl.withAlphaComponent(0.22).setFill()
                NSBezierPath(rect: NSRect(x: x * s, y: y - 14 * s, width: 300 * s, height: 50 * s)).fill()
                hl.setFill()
            } else {
                NSColor(white: 0.78, alpha: 1).setFill()
            }
            let w: CGFloat = [228, 190, 214, 160, 228, 120, 200, 170][i]
            NSBezierPath(roundedRect: NSRect(x: (x + 36) * s, y: y, width: w * s, height: 22 * s),
                         xRadius: 11 * s, yRadius: 11 * s).fill()
        }
    }
    page(160, NSColor(calibratedRed: 0.9, green: 0.25, blue: 0.25, alpha: 1), [2, 3])
    page(564, NSColor(calibratedRed: 0.15, green: 0.7, blue: 0.35, alpha: 1), [1, 2, 3])

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in specs {
    try! render(px).write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name + ".png"))
}
