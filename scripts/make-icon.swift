// Draws the app icon and writes an .iconset folder: swift scripts/make-icon.swift <folder>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ s: CGFloat) {
    func disc(_ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: (0.5 - r) * s, y: (0.5 - r) * s, width: 2 * r * s, height: 2 * r * s)) }
    let amber = NSColor(red: 1, green: 0.78, blue: 0.33, alpha: 1)
    NSGradient(starting: NSColor(red: 0.09, green: 0.42, blue: 0.40, alpha: 1), ending: NSColor(red: 0.04, green: 0.17, blue: 0.22, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: NSRect(x: 0.1 * s, y: 0.1 * s, width: 0.8 * s, height: 0.8 * s), xRadius: 0.18 * s, yRadius: 0.18 * s), angle: -90)
    NSColor(red: 0.02, green: 0.055, blue: 0.065, alpha: 1).setFill()
    disc(0.31).fill()
    // Loudness around the groove, as on the deck itself.
    let spokes = NSBezierPath()
    for i in 0..<48 {
        let a = CGFloat(i) / 48 * 2 * .pi, beat = CGFloat(i % 12) / 12, half = 0.02 + 0.055 * exp(-beat * 4)
        for (k, r) in [0.215 - half, 0.215 + half].enumerated() {
            let p = NSPoint(x: (0.5 + sin(a) * r) * s, y: (0.5 + cos(a) * r) * s)
            if k == 0 { spokes.move(to: p) } else { spokes.line(to: p) }
        }
    }
    spokes.lineWidth = 0.011 * s
    spokes.lineCapStyle = .round
    amber.setStroke()
    spokes.stroke()
    amber.setFill()
    disc(0.1).fill()
    NSColor(red: 0.04, green: 0.17, blue: 0.22, alpha: 1).setFill()
    disc(0.022).fill()
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        draw(CGFloat(pixels))
        try image.representation(using: .png, properties: [:])!
            .write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
    }
}
