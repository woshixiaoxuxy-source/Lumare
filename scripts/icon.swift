// Generate every icon size from the same vector drawing, including Retina assets.
import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}
func icon(_ pixels: Int) throws -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    let scale = CGFloat(pixels) / 1024
    let c = context.cgContext
    c.scaleBy(x: scale, y: scale)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 191, yRadius: 191)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -14*scale), blur: 26*scale,
                color: NSColor.black.withAlphaComponent(0.36).cgColor)
    color(0x302d79).setFill()
    tile.fill()
    c.restoreGState()
    NSGradient(colors: [0x878cff, 0x5148cf, 0x262369].map(color))!.draw(in: tile, angle: -65)
    NSColor.white.withAlphaComponent(0.23).setStroke()
    tile.lineWidth = 5
    tile.stroke()
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -9*scale), blur: 20*scale,
                color: color(0x22134e).withAlphaComponent(0.5).cgColor)
    NSColor.white.setStroke()
    for i in 0..<4 {
        c.saveGState()
        c.translateBy(x: 512, y: 512)
        c.rotate(by: CGFloat(i) * .pi/2)
        let corner = NSBezierPath()
        corner.move(to: .init(x: -118,y: 264))
        corner.line(to: .init(x: -175,y: 264))
        corner.curve(to: .init(x: -264,y: 175), controlPoint1: .init(x: -225,y: 264),
                     controlPoint2: .init(x: -264,y: 225))
        corner.line(to: .init(x: -264,y: 118))
        corner.lineWidth = 66
        corner.lineCapStyle = .round
        corner.stroke()
        c.restoreGState()
    }
    let dot = NSBezierPath(ovalIn: .init(x: 342, y: 342, width: 340, height: 340))
    color(0xf33750).setFill()
    dot.fill()
    c.restoreGState()
    NSGradient(colors: [0xffb997, 0xff635f, 0xef2245].map(color))!.draw(in: dot, angle: -67)
    NSColor.white.withAlphaComponent(0.42).setStroke()
    dot.lineWidth = 7
    dot.stroke()
    context.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let file = "icon_\(size)x\(size)" + (scale == 1 ? "" : "@2x") + ".png"
        try icon(size * scale).write(to: output.appendingPathComponent(file))
    }
}
