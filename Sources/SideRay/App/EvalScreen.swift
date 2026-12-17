import AppKit
import CoreGraphics

/// Renders an eval case's `screen` description into a mock macOS screenshot (menu bar + one window), so cases
/// stay plain text. Deliberately plain: it tests whether the model reads and judges the content, not whether it
/// can parse a pixel-perfect UI.
@MainActor
enum EvalScreen {
    static let size = CGSize(width: 1440, height: 900)

    static func render(_ s: EvalCase.Screen, app: String, time: Date) -> CGImage? {
        let size = Self.size, menuBarHeight: CGFloat = 26
        let w = Int(size.width), h = Int(size.height)
        guard let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: 1, y: -1)
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        defer { NSGraphicsContext.current = prev }

        let dark = s.dark ?? false
        let mono = s.mono ?? dark
        // Desktop
        NSColor(calibratedRed: 0.30, green: 0.38, blue: 0.52, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        // Menu bar
        NSColor(white: 0.96, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: size.width, height: menuBarHeight).fill()
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "zh_CN")
        tf.dateFormat = "M月d日 EEE HH:mm"
        let menus = "文件   编辑   显示   窗口   帮助"
        let textY = (menuBarHeight - 18) / 2
        draw("  \(app)     \(menus)", at: CGPoint(x: 8, y: textY), font: .boldSystemFont(ofSize: 14), color: .black)
        let clock = tf.string(from: time)
        let cw = (clock as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width
        draw(clock, at: CGPoint(x: size.width - cw - 16, y: textY), font: .systemFont(ofSize: 14), color: .black)

        // Window
        let win = NSRect(x: 50, y: menuBarHeight + 20, width: size.width - 100, height: size.height - menuBarHeight - 44)
        let path = NSBezierPath(roundedRect: win, xRadius: 10, yRadius: 10)
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill()
        path.fill()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        // Title bar
        var y = win.minY
        (dark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.91, alpha: 1)).setFill()
        NSRect(x: win.minX, y: y, width: win.width, height: 34).fill()
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            c.setFill()
            NSBezierPath(ovalIn: NSRect(x: win.minX + 14 + CGFloat(i) * 20, y: y + 11, width: 12, height: 12)).fill()
        }
        let title = s.title ?? app
        let tw = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        draw(title, at: CGPoint(x: win.midX - tw / 2, y: y + 9), font: .systemFont(ofSize: 13),
             color: dark ? NSColor(white: 0.85, alpha: 1) : NSColor(white: 0.25, alpha: 1))
        y += 34
        // Address bar
        if let url = s.url {
            (dark ? NSColor(white: 0.18, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
            NSRect(x: win.minX, y: y, width: win.width, height: 40).fill()
            let field = NSRect(x: win.minX + 120, y: y + 7, width: win.width - 240, height: 26)
            (dark ? NSColor(white: 0.28, alpha: 1) : NSColor.white).setFill()
            NSBezierPath(roundedRect: field, xRadius: 6, yRadius: 6).fill()
            draw(url, at: CGPoint(x: field.minX + 12, y: field.minY + 4), font: .systemFont(ofSize: 14),
                 color: dark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.15, alpha: 1))
            y += 40
        }
        if let banner = s.banner {
            NSColor(calibratedRed: 1, green: 0.95, blue: 0.75, alpha: 1).setFill()
            NSRect(x: win.minX, y: y, width: win.width, height: 32).fill()
            draw("ⓘ  " + banner, at: CGPoint(x: win.minX + 16, y: y + 7), font: .systemFont(ofSize: 14),
                 color: NSColor(white: 0.15, alpha: 1))
            y += 32
        }
        // Body
        let base: NSColor = dark ? NSColor(white: 0.87, alpha: 1) : NSColor(white: 0.12, alpha: 1)
        var ly = y + 14
        let textWidth = win.width - 48
        for raw in s.lines {
            let (text, color, bold) = style(raw, base: base, dark: dark)
            let font: NSFont = mono
                ? .monospacedSystemFont(ofSize: 15, weight: bold ? .bold : .regular)
                : (bold ? .boldSystemFont(ofSize: 17) : .systemFont(ofSize: 16))
            let str = NSAttributedString(string: text.isEmpty ? " " : text, attributes: [.font: font, .foregroundColor: color])
            let rect = str.boundingRect(with: NSSize(width: textWidth, height: 1000), options: [.usesLineFragmentOrigin])
            if ly + rect.height > win.maxY - 10 { break }
            str.draw(with: NSRect(x: win.minX + 24, y: ly, width: textWidth, height: rect.height + 2),
                     options: [.usesLineFragmentOrigin])
            ly += max(rect.height, font.pointSize * 1.2) + (mono ? 3 : 7)
        }
        NSGraphicsContext.restoreGraphicsState()
        return cg.makeImage()
    }

    /// "~r text" → red, "~g" green, "~y" yellow, "~d" dim, "~b" bold (combinable: "~rb").
    static func style(_ raw: String, base: NSColor, dark: Bool) -> (String, NSColor, Bool) {
        guard raw.hasPrefix("~"), let space = raw.firstIndex(of: " ") else { return (raw, base, false) }
        let flags = raw[raw.index(after: raw.startIndex)..<space]
        guard !flags.isEmpty, flags.allSatisfy({ "rgydb".contains($0) }) else { return (raw, base, false) }
        var color = base
        if flags.contains("r") { color = dark ? NSColor(calibratedRed: 1, green: 0.42, blue: 0.4, alpha: 1) : .systemRed }
        if flags.contains("g") { color = dark ? NSColor(calibratedRed: 0.45, green: 0.85, blue: 0.45, alpha: 1) : NSColor(calibratedRed: 0.1, green: 0.55, blue: 0.2, alpha: 1) }
        if flags.contains("y") { color = dark ? NSColor(calibratedRed: 0.95, green: 0.8, blue: 0.3, alpha: 1) : NSColor(calibratedRed: 0.7, green: 0.5, blue: 0, alpha: 1) }
        if flags.contains("d") { color = NSColor(white: 0.55, alpha: 1) }
        return (String(raw[raw.index(after: space)...]), color, flags.contains("b"))
    }

    private static func draw(_ s: String, at p: CGPoint, font: NSFont, color: NSColor) {
        (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: color])
    }
}
