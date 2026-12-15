// Draws the app icon: swift icon.swift <output.iconset>
import AppKit
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: NSColor) {
        c.setFill(); NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
    }
    let ink = NSColor(red: 0.09, green: 0.08, blue: 0.07, alpha: 1)
    box(100, 100, 824, 824, 185, NSColor(red: 1, green: 0.74, blue: 0.16, alpha: 1))
    box(100, 312, 824, 400, 0, ink)
    for i in 0..<8 { for y in [334, 646] { box(130 + CGFloat(i) * 102, CGFloat(y), 50, 44, 10, NSColor(red: 1, green: 0.74, blue: 0.16, alpha: 1)) } }
    box(345, 402, 334, 220, 14, NSColor(red: 0.98, green: 0.95, blue: 0.88, alpha: 1))
    box(100, 402, 215, 220, 0, NSColor(red: 0.86, green: 0.25, blue: 0.16, alpha: 1))
    box(709, 402, 215, 220, 0, NSColor(red: 0.2, green: 0.5, blue: 0.55, alpha: 1))
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: out.appendingPathComponent("icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: out.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
