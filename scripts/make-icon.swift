// Draws the app icon: a page with lines of text and a downward arrow.
// Run `swift scripts/make-icon.swift` from the project folder to redraw Resources/AppIcon.icns.
import AppKit

func draw(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(pixels) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)

    func fill(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height),
                     xRadius: radius, yRadius: radius).fill()
    }

    fill(100, 100, 824, 824, radius: 185, NSColor(white: 0.22, alpha: 1))
    fill(272, 212, 480, 600, radius: 36, .white)
    for (y, width) in [(680, 320), (592, 320), (504, 200)] {
        fill(352, CGFloat(y), CGFloat(width), 36, radius: 18, NSColor(white: 0.72, alpha: 1))
    }
    fill(482, 350, 60, 110, radius: 0, NSColor(white: 0.22, alpha: 1))
    let head = NSBezierPath()
    head.move(to: NSPoint(x: 412, y: 362))
    head.line(to: NSPoint(x: 612, y: 362))
    head.line(to: NSPoint(x: 512, y: 262))
    head.close()
    NSColor(white: 0.22, alpha: 1).setFill()
    head.fill()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let iconset = URL.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }
for points in [16, 32, 128, 256, 512] {
    try draw(pixels: points).write(to: iconset.appending(path: "icon_\(points)x\(points).png"))
    try draw(pixels: points * 2).write(to: iconset.appending(path: "icon_\(points)x\(points)@2x.png"))
}
let iconutil = try Process.run(
    URL(filePath: "/usr/bin/iconutil"),
    arguments: ["--convert", "icns", "--output", "Resources/AppIcon.icns", iconset.path])
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
