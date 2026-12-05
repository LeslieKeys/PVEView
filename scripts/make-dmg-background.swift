import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let platform = CommandLine.arguments[2]
let version = CommandLine.arguments[3]
let width = 720
let height = 420

func color(_ rgb: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255,
            green: CGFloat(rgb >> 8 & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func text(_ value: String, y: CGFloat, font: NSFont, ink: NSColor) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
    let size = (value as NSString).size(withAttributes: attributes)
    (value as NSString).draw(at: NSPoint(x: (CGFloat(width) - size.width) / 2, y: y),
                             withAttributes: attributes)
}

for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
                                  pixelsHigh: height * scale, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(scale))
    transform.concat()

    let bounds = NSRect(x: 0, y: 0, width: width, height: height)
    NSGradient(starting: color(0xF7FBFF), ending: color(0xD5E3FA))!.draw(in: bounds, angle: -32)
    for (center, diameter, tint) in [(NSPoint(x: 12, y: 46), 440.0, color(0x81F1E4, alpha: 0.44)),
                                    (NSPoint(x: 714, y: 374), 540.0, color(0x8B9FFA, alpha: 0.48))] {
        let glow = NSBezierPath(ovalIn: CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                               width: diameter, height: diameter))
        NSGradient(starting: tint, ending: tint.withAlphaComponent(0))!.draw(in: glow, relativeCenterPosition: .zero)
    }

    text("PVEView", y: 333, font: .systemFont(ofSize: 43, weight: .bold), ink: color(0x102743))
    text("SPICE REMOTE DESKTOP  /  macOS", y: 307,
         font: .monospacedSystemFont(ofSize: 12, weight: .semibold), ink: color(0x385777))

    // Finder icon centers: (186, 216) and (534, 216), measured from the top left.
    for x in [186.0, 534.0] {
        let well = NSBezierPath(roundedRect: CGRect(x: x - 75, y: 123, width: 150, height: 150),
                                xRadius: 37, yRadius: 37)
        NSGradient(starting: color(0xFFFFFF, alpha: 0.82), ending: color(0xFFFFFF, alpha: 0.23))!
            .draw(in: well, angle: -90)
        color(0xFFFFFF, alpha: 0.95).setStroke()
        well.lineWidth = 1.5
        well.stroke()
    }

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 324, y: 204))
    arrow.line(to: NSPoint(x: 396, y: 204))
    arrow.move(to: NSPoint(x: 381, y: 219))
    arrow.line(to: NSPoint(x: 396, y: 204))
    arrow.line(to: NSPoint(x: 381, y: 189))
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 3.5
    color(0x367495).setStroke()
    arrow.stroke()

    text("将 PVEView 拖入「应用程序」", y: 78,
         font: .systemFont(ofSize: 17, weight: .semibold), ink: color(0x183956))
    text("\(platform)  ·  macOS 13+  ·  v\(version)", y: 49,
         font: .monospacedSystemFont(ofSize: 11, weight: .medium), ink: color(0x385777))

    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}
