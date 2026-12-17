// Renders the SideRay app icon into an .iconset: the same flat character as the built-in avatar (RayAvatar),
// peeking over a ledge with two little paws — a friend leaning in from the side of your screen.
// Usage: swift scripts/make-icon.swift <out.iconset>   (scripts/make-icon.sh wraps this + iconutil)
import AppKit

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
// Keep in sync with RayAvatar.coral / .ink (the body there is coral; here the tile is, and she's cream on it).
let coralTop = rgb(1.00, 0.50, 0.40)
let coralBottom = rgb(0.96, 0.36, 0.33)
let ledge = rgb(0.80, 0.26, 0.25)
let cream = rgb(1.00, 0.98, 0.96)
let ink = rgb(0.14, 0.13, 0.18)

/// One icon at `px` pixels, drawn on Apple's 1024 grid (824 pt rounded square, 100 pt margin).
func render(px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    // Tile: coral rounded square with a soft drop shadow.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let drop = NSShadow()
    drop.shadowColor = NSColor.black.withAlphaComponent(0.30)
    drop.shadowBlurRadius = 24
    drop.shadowOffset = NSSize(width: 0, height: -10)
    drop.set()
    coralBottom.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(colors: [coralTop, coralBottom])!.draw(in: tile, angle: -90)

    // Her head above the ledge (the lower part is hidden behind it).
    let ledgeTop: CGFloat = 395
    let c = NSPoint(x: 512, y: 405), r: CGFloat = 285
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: NSRect(x: 0, y: ledgeTop, width: 1024, height: 1024)).addClip()
    cream.setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).fill()
    NSGraphicsContext.restoreGraphicsState()

    // The ledge.
    ledge.setFill()
    NSRect(x: 0, y: 0, width: 1024, height: ledgeTop).fill()

    // Two paws gripping the edge: a ledge-coloured outline separates them from her body, and two short
    // grooves at the bottom read as fingers curled over the edge.
    let pw: CGFloat = 132, ph: CGFloat = 104
    for dx in [-178.0, 178.0] as [CGFloat] {
        let paw = NSBezierPath(roundedRect: NSRect(x: c.x + dx - pw / 2, y: ledgeTop - ph / 2 + 6, width: pw, height: ph),
                               xRadius: ph / 2, yRadius: ph / 2)
        ledge.setStroke(); paw.lineWidth = 16; paw.stroke()
        cream.setFill(); paw.fill()
        ledge.setStroke()
        for fx in [-pw / 6, pw / 6] {
            let groove = NSBezierPath()
            groove.lineWidth = 10; groove.lineCapStyle = .round
            groove.move(to: NSPoint(x: c.x + dx + fx, y: ledgeTop - ph / 2 + 6))
            groove.line(to: NSPoint(x: c.x + dx + fx, y: ledgeTop - ph / 2 + 34))
            groove.stroke()
        }
    }

    // Eyes: two round dots.
    ink.setFill()
    let er: CGFloat = 36
    for dx in [-88.0, 88.0] as [CGFloat] {
        NSBezierPath(ovalIn: NSRect(x: c.x + dx - er, y: 565 - er, width: 2 * er, height: 2 * er)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()   // tile clip

    // Hairline edge so it reads on any dock.
    NSColor.black.withAlphaComponent(0.10).setStroke()
    shape.lineWidth = 3
    shape.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = render(px: base * scale).representation(using: .png, properties: [:])!
        try png.write(to: out.appendingPathComponent(name))
    }
}
print("wrote \(out.path)")
