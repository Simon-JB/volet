// Draws the app icon, two shutters with one ajar: swift scripts/icon.swift <output.iconset>
import AppKit
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func rgb(_ v: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a) }

/// A shutter from its hinge to its free edge. Turned towards the viewer, the free edge looks taller.
struct Shutter {
    let hinge: CGFloat, free: CGFloat, low: CGFloat, high: CGFloat, grows: CGFloat
    /// `u` goes from hinge to free edge, `v` from bottom to top.
    func at(_ u: CGFloat, _ v: CGFloat) -> NSPoint {
        let g = grows * u, y0 = low - g, y1 = high + g
        return NSPoint(x: hinge + (free - hinge) * u, y: y0 + (y1 - y0) * v)
    }
    func quad(_ u0: CGFloat, _ u1: CGFloat, _ v0: CGFloat, _ v1: CGFloat, _ r: CGFloat) -> NSBezierPath {
        let p = [at(u0, v0), at(u1, v0), at(u1, v1), at(u0, v1)], path = NSBezierPath()
        path.move(to: NSPoint(x: (p[3].x + p[0].x) / 2, y: (p[3].y + p[0].y) / 2))
        for i in 0..<4 { path.appendArc(from: p[i], to: p[(i + 1) % 4], radius: r) }
        path.close()
        return path
    }
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    // Tiny sizes get fewer, thicker slats and a wider gap.
    let tiny = px <= 32, slats = tiny ? 3 : 6
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: rgb(0x37338C), ending: rgb(0x16133F))!.draw(in: body, angle: -90)

    let low: CGFloat = tiny ? 226 : 236, high: CGFloat = tiny ? 798 : 788, left: CGFloat = tiny ? 180 : 198, right = 1024 - left
    let closed = Shutter(hinge: left, free: tiny ? 480 : 506, low: low, high: high, grows: 0)
    let ajar = Shutter(hinge: right, free: tiny ? 660 : 648, low: low, high: high, grows: tiny ? 50 : 60)
    // Only as wide as the gap, reaching a little behind both.
    let opening = NSBezierPath(rect: NSRect(x: closed.free - 40, y: low, width: ajar.free - closed.free + 80, height: high - low))
    NSGraphicsContext.saveGraphicsState()
    if !tiny { let glow = NSShadow(); glow.shadowColor = rgb(0xFFA63D, 0.8); glow.shadowBlurRadius = 120 * CGFloat(px) / 1024; glow.set() }
    rgb(0xFFB547).setFill(); opening.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [rgb(0xFFF1C9), rgb(0xFFC45C), rgb(0xFF9A2E)])!.draw(in: opening, relativeCenterPosition: NSPoint(x: 0, y: 0.1))

    for (s, isAjar) in [(closed, false), (ajar, true)] {
        let panel = s.quad(0, 1, 0, 1, 20)
        NSGraphicsContext.saveGraphicsState()
        if isAjar, !tiny { let d = NSShadow(); d.shadowColor = rgb(0x120E33, 0.55); d.shadowBlurRadius = 34 * CGFloat(px) / 1024; d.shadowOffset = NSSize(width: 0, height: -10 * CGFloat(px) / 1024); d.set() }
        rgb(0x5B57D6).setFill(); panel.fill()
        NSGraphicsContext.restoreGraphicsState()
        // The turned one catches less light at its hinge.
        NSGradient(starting: rgb(isAjar ? 0x4540B4 : 0x6A66E6), ending: rgb(isAjar ? 0x7D79F5 : 0x5651CC))!.draw(in: panel, angle: isAjar ? 180 : -90)
        let edge: CGFloat = isAjar ? 0.17 : 0.12, top: CGFloat = 0.08, step = (1 - top * 2) / CGFloat(slats), fill: CGFloat = tiny ? 0.5 : 0.56
        for i in 0..<slats {
            let v = top + step * (CGFloat(i) + (1 - fill) / 2)
            let slat = s.quad(edge, 1 - edge, v, v + step * fill, tiny ? 12 : 13)
            // One is lit, like the row the cursor is on.
            let lit = px > 16 && !isAjar && i == slats - 2
            (lit ? rgb(0xFFC867) : isAjar ? rgb(0x2B2780, 0.75) : rgb(0x322D92, 0.8)).setFill(); slat.fill()
        }
        // Light on the edge beside the gap.
        NSGraphicsContext.saveGraphicsState()
        panel.addClip()
        rgb(0xFFDFA3, isAjar ? 0.95 : 0.75).setFill(); s.quad(tiny ? 0.93 : isAjar ? 0.945 : 0.975, 1.2, -0.2, 1.2, 0.01).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! render(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s).png"))
    try! render(s * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)@2x.png"))
}
