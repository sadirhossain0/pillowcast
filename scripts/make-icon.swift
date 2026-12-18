// Draws Pillowcast's app icon and writes Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift <output-dir>
import AppKit

let outputDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Pillowcast.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // macOS icon grid: an 824/1024 rounded square with a soft drop shadow.
    let inset = s * 100 / 1024
    let tile = NSRect(x: inset, y: inset * 1.15, width: s - inset * 2, height: s - inset * 2)
    let path = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)

    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = s * 0.025
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.set()
    NSColor.black.setFill()
    path.fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    NSGradient(colors: [
        NSColor(red: 0.40, green: 0.30, blue: 0.92, alpha: 1),
        NSColor(red: 0.16, green: 0.11, blue: 0.42, alpha: 1),
        NSColor(red: 0.06, green: 0.05, blue: 0.16, alpha: 1),
    ])!.draw(in: path, angle: -60)

    // A few stars.
    NSColor.white.withAlphaComponent(0.85).setFill()
    for (x, y, r) in [(0.70, 0.74, 0.012), (0.78, 0.60, 0.008), (0.62, 0.84, 0.007), (0.82, 0.80, 0.010)] {
        let c = NSPoint(x: tile.minX + tile.width * x, y: tile.minY + tile.height * y)
        let rr = tile.width * r
        NSBezierPath(ovalIn: NSRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)).fill()
    }

    // Crescent moon: a disc with an offset disc cut out of it.
    let moonR = tile.width * 0.30
    let moonC = NSPoint(x: tile.midX - tile.width * 0.04, y: tile.midY + tile.height * 0.02)
    let moon = NSBezierPath(ovalIn: NSRect(x: moonC.x - moonR, y: moonC.y - moonR, width: moonR * 2, height: moonR * 2))
    let cutR = moonR * 0.86
    let cutC = NSPoint(x: moonC.x + moonR * 0.48, y: moonC.y + moonR * 0.30)
    let cut = NSBezierPath(ovalIn: NSRect(x: cutC.x - cutR, y: cutC.y - cutR, width: cutR * 2, height: cutR * 2))
    NSGraphicsContext.current?.saveGraphicsState()
    let clip = NSBezierPath(rect: tile)
    clip.append(cut.reversed)
    clip.addClip()
    NSGradient(colors: [
        NSColor(red: 1.0, green: 0.96, blue: 0.86, alpha: 1),
        NSColor(red: 0.98, green: 0.86, blue: 0.62, alpha: 1),
    ])!.draw(in: moon, angle: -90)
    NSGraphicsContext.current?.restoreGraphicsState()

    // Play triangle resting in the crescent's hollow.
    let triH = tile.width * 0.20
    let triC = NSPoint(x: tile.midX + tile.width * 0.09, y: tile.midY - tile.height * 0.04)
    let play = NSBezierPath()
    play.move(to: NSPoint(x: triC.x - triH * 0.40, y: triC.y + triH * 0.5))
    play.line(to: NSPoint(x: triC.x + triH * 0.55, y: triC.y))
    play.line(to: NSPoint(x: triC.x - triH * 0.40, y: triC.y - triH * 0.5))
    play.close()
    play.lineJoinStyle = .round
    play.lineWidth = triH * 0.12
    NSColor.white.setFill()
    NSColor.white.setStroke()
    play.fill()
    play.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(String, Int)] = [
    ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
    ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512),
    ("512x512", 512), ("512x512@2x", 1024),
]
for (name, px) in sizes {
    try render(px).write(to: iconset.appendingPathComponent("icon_\(name).png"))
}

try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", outputDir.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try render(1024).write(to: outputDir.appendingPathComponent("AppIcon-1024.png"))
print("Wrote \(outputDir.appendingPathComponent("AppIcon.icns").path)")
