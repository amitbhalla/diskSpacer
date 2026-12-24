// Draws the app icon: a survey map of a disk with one parcel hatched for clearance.
import AppKit
let out = CommandLine.arguments[1]
func c(_ h: UInt32) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let g = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824), shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35)); g.addPath(shape); g.setFillColor(c(0xF1F2EE)); g.fillPath(); g.restoreGState()
    g.addPath(shape); g.clip()
    let gap: CGFloat = px < 64 ? 30 : 18
    // x, y, w, h in a 0–1 square, origin bottom left
    let parcels: [(CGFloat, CGFloat, CGFloat, CGFloat, UInt32)] = [
        (0, 0.36, 0.56, 0.64, 0xD8B04C), (0.56, 0.58, 0.44, 0.42, 0x2C6A9E), (0.56, 0.36, 0.25, 0.22, 0x77AECF), (0.81, 0.36, 0.19, 0.22, 0x3F9490),
        (0, 0, 0.34, 0.36, 0x5B8F5A), (0.34, 0, 0.36, 0.36, 0xB4583F), (0.70, 0, 0.30, 0.36, 0xB88F62)]
    let area = body.insetBy(dx: gap * 0.9, dy: gap * 0.9)
    g.addPath(CGPath(roundedRect: area, cornerWidth: 170, cornerHeight: 170, transform: nil)); g.clip()
    for (i, p) in parcels.enumerated() {
        let r = CGRect(x: area.minX + p.0 * area.width, y: area.minY + p.1 * area.height, width: p.2 * area.width, height: p.3 * area.height).insetBy(dx: gap / 2, dy: gap / 2)
        let path = CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil)
        g.addPath(path); g.setFillColor(c(p.4)); g.fillPath()
        if i == 0 {
            g.saveGState(); g.addPath(path); g.clip(); g.setStrokeColor(c(0x24302C)); let step: CGFloat = px < 64 ? 120 : 62; g.setLineWidth(px < 64 ? 34 : 15)
            var x = r.minX - r.height; while x < r.maxX { g.move(to: CGPoint(x: x, y: r.minY)); g.addLine(to: CGPoint(x: x + r.height, y: r.maxY)); x += step }
            g.strokePath(); g.restoreGState()
        }
    }
    let rep = NSBitmapImageRep(cgImage: g.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
