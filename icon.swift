// Vẽ lại icon của app: `swift icon.swift` tạo AppIcon.icns và logo.png.
import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

/// Mọi toạ độ tính trên khung 1024×1024.
func drawIcon() {
    // Nền bo góc theo lưới icon của macOS.
    let tile = NSBezierPath(
        roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: color(0x131826), ending: color(0x2C3650))!.draw(in: tile, angle: 90)

    // Đường CPU.
    let points = [(196, 520), (318, 520), (392, 664), (492, 436), (598, 758), (690, 560),
                  (828, 560)].map { NSPoint(x: $0.0, y: $0.1) }
    let line = NSBezierPath()
    line.move(to: points[0])
    points.dropFirst().forEach { line.line(to: $0) }

    let area = line.copy() as! NSBezierPath
    area.line(to: NSPoint(x: 828, y: 420))
    area.line(to: NSPoint(x: 196, y: 420))
    area.close()
    NSGradient(starting: color(0x3B9DFF).withAlphaComponent(0),
               ending: color(0x3B9DFF).withAlphaComponent(0.45))!.draw(in: area, angle: 90)

    line.lineWidth = 46
    line.lineCapStyle = .round
    line.lineJoinStyle = .round
    color(0x4FB0FF).setStroke()
    line.stroke()

    // Thanh RAM.
    let bar = NSRect(x: 196, y: 256, width: 632, height: 88)
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: bar, xRadius: 44, yRadius: 44).addClip()
    color(0x465170).setFill()
    bar.fill()
    var x = bar.minX
    for (hex, width) in [(0x3B9DFF, 250.0), (0xFF9F2E, 120.0), (0xC85CF0, 140.0)] {
        color(hex).setFill()
        NSRect(x: x, y: bar.minY, width: CGFloat(width), height: bar.height).fill()
        x += CGFloat(width)
    }
    NSGraphicsContext.restoreGraphicsState()
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(size) / 1024)
    transform.concat()
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(size: size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size: size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try png(size: 256).write(to: URL(fileURLWithPath: "logo.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "AppIcon.icns"]
try iconutil.run()
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
