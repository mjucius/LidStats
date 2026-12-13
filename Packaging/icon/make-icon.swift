// Draws the LidStats app icon and writes Packaging/AppIcon.icns.
// Run from the project directory: swift Packaging/icon/make-icon.swift
import AppKit

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let pixels = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = size / 1024
    let transform = NSAffineTransform()
    transform.scale(by: scale)
    transform.concat()

    // macOS icon grid: 824 pt rounded square centered on a 1024 canvas.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 28
    shadow.set()
    NSColor.black.setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()
    NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.19, blue: 0.27, alpha: 1),
                        NSColor(srgbRed: 0.05, green: 0.07, blue: 0.11, alpha: 1)])!
        .draw(in: tile, angle: -90)

    // Pulse line rising above the closed laptop: the Mac is still working.
    let pulse = NSBezierPath()
    let points: [NSPoint] = [(232, 520), (360, 520), (420, 600), (490, 410), (566, 700), (632, 480),
                             (690, 560), (792, 560)].map { NSPoint(x: $0.0, y: $0.1) }
    pulse.move(to: points[0])
    for point in points.dropFirst() { pulse.line(to: point) }
    pulse.lineWidth = 46
    pulse.lineCapStyle = .round
    pulse.lineJoinStyle = .round
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = NSColor(srgbRed: 0.25, green: 0.95, blue: 0.6, alpha: 0.55)
    glow.shadowBlurRadius = 40
    glow.set()
    NSColor(srgbRed: 0.3, green: 0.9, blue: 0.55, alpha: 1).setStroke()
    pulse.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let stroke = pulse.copy() as! NSBezierPath
    let strokeBounds = NSRect(x: 200, y: 380, width: 624, height: 360)
    NSGraphicsContext.saveGraphicsState()
    // Paint the line with a green-to-teal gradient by clipping to its stroked outline.
    let cgPath = stroke.cgPath.copy(strokingWithWidth: 46, lineCap: .round, lineJoin: .round, miterLimit: 10)
    let context = NSGraphicsContext.current!.cgContext
    context.addPath(cgPath)
    context.clip()
    NSGradient(colors: [NSColor(srgbRed: 0.35, green: 0.95, blue: 0.5, alpha: 1),
                        NSColor(srgbRed: 0.2, green: 0.8, blue: 0.95, alpha: 1)])!
        .draw(in: strokeBounds, angle: 0)
    NSGraphicsContext.restoreGraphicsState()

    // Closed MacBook seen from the front: one slab, lid over base, with a seam and the thumb notch.
    let slab = NSRect(x: 232, y: 262, width: 560, height: 66)
    let seamY: CGFloat = 298
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: slab, xRadius: 24, yRadius: 24).addClip()
    NSGradient(colors: [NSColor(white: 0.95, alpha: 1), NSColor(white: 0.80, alpha: 1)])!
        .draw(in: NSRect(x: slab.minX, y: seamY, width: slab.width, height: slab.maxY - seamY), angle: -90)
    NSGradient(colors: [NSColor(white: 0.74, alpha: 1), NSColor(white: 0.56, alpha: 1)])!
        .draw(in: NSRect(x: slab.minX, y: slab.minY, width: slab.width, height: seamY - slab.minY), angle: -90)
    NSGraphicsContext.saveGraphicsState()
    NSRect(x: slab.minX, y: seamY, width: slab.width, height: slab.maxY - seamY).clip()
    NSColor(white: 0.66, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 462, y: seamY - 11, width: 100, height: 22)).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor(white: 0.38, alpha: 1).setFill()
    NSRect(x: slab.minX, y: seamY - 1.5, width: slab.width, height: 3).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let name = factor == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let data = drawIcon(size: CGFloat(base * factor)).representation(using: .png, properties: [:])!
        try data.write(to: iconset.appendingPathComponent(name))
    }
}
let preview = drawIcon(size: 1024).representation(using: .png, properties: [:])!
try preview.write(to: URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/dev/null"))
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "Packaging/AppIcon.icns"]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote Packaging/AppIcon.icns")
