// One-off generator for Resources/dmg-background.png (+@2x) and dmg-background.tiff.
// Run: swift Tools/make-dmg-background.swift   (output goes to Resources/)
import AppKit

func render(scale: Int, to path: String) {
    let w = 640 * scale, h = 400 * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 640, height: 400)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(srgbRed: 0xF0/255, green: 0xF0/255, blue: 0xF5/255, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 640, height: 400).fill()
    // Chevron centred between the icons (x 160 and 480); y is flipped (origin bottom-left).
    let cx: CGFloat = 320, cy: CGFloat = 400 - 190
    let chevron = NSBezierPath()
    chevron.move(to: NSPoint(x: cx - 12, y: cy + 26))
    chevron.line(to: NSPoint(x: cx + 14, y: cy))
    chevron.line(to: NSPoint(x: cx - 12, y: cy - 26))
    chevron.lineWidth = 9
    chevron.lineCapStyle = .round as NSBezierPath.LineCapStyle
    chevron.lineJoinStyle = .round as NSBezierPath.LineJoinStyle
    NSColor(srgbRed: 0.18, green: 0.18, blue: 0.22, alpha: 1).setStroke()
    chevron.stroke()
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
render(scale: 1, to: "Resources/dmg-background.png")
render(scale: 2, to: "Resources/dmg-background@2x.png")
