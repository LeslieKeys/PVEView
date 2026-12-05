import AppKit
import Foundation

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fileManager = FileManager.default
try? fileManager.removeItem(at: outputURL)
try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: true)

let iconSizes: [(String, CGFloat)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    let transform = NSAffineTransform()
    transform.scale(by: size / 1024)
    transform.concat()

    let background = NSBezierPath(roundedRect: CGRect(x: 28, y: 28, width: 968, height: 968), xRadius: 218, yRadius: 218)
    NSGradient(colors: [
        NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.43, alpha: 1),
        NSColor(calibratedRed: 0.035, green: 0.075, blue: 0.16, alpha: 1)
    ])!.draw(in: background, angle: 135)

    let screen = NSBezierPath(roundedRect: CGRect(x: 170, y: 255, width: 684, height: 500), xRadius: 86, yRadius: 86)
    NSGradient(colors: [
        NSColor(calibratedRed: 0.87, green: 0.98, blue: 1, alpha: 0.94),
        NSColor(calibratedRed: 0.28, green: 0.78, blue: 0.96, alpha: 0.72),
        NSColor(calibratedRed: 0.37, green: 0.95, blue: 0.88, alpha: 0.88)
    ])!.draw(in: screen, angle: 135)
    NSColor.white.withAlphaComponent(0.72).setStroke()
    screen.lineWidth = 4
    screen.stroke()

    let display = NSBezierPath(roundedRect: CGRect(x: 197, y: 282, width: 630, height: 446), xRadius: 61, yRadius: 61)
    NSGradient(colors: [
        NSColor(calibratedRed: 0.16, green: 0.36, blue: 0.58, alpha: 0.92),
        NSColor(calibratedRed: 0.035, green: 0.075, blue: 0.16, alpha: 0.97)
    ])!.draw(in: display, angle: 90)
    NSColor.white.withAlphaComponent(0.32).setStroke()
    display.lineWidth = 3
    display.stroke()

    let glassSheen = NSBezierPath()
    glassSheen.lineWidth = 18
    glassSheen.lineCapStyle = .round
    glassSheen.move(to: NSPoint(x: 285, y: 675))
    glassSheen.curve(to: NSPoint(x: 545, y: 691), controlPoint1: NSPoint(x: 350, y: 717), controlPoint2: NSPoint(x: 440, y: 716))
    NSColor.white.withAlphaComponent(0.24).setStroke()
    glassSheen.stroke()

    let pointer = NSBezierPath()
    pointer.move(to: NSPoint(x: 470, y: 628))
    pointer.line(to: NSPoint(x: 470, y: 391))
    pointer.curve(to: NSPoint(x: 638, y: 506), controlPoint1: NSPoint(x: 503, y: 395), controlPoint2: NSPoint(x: 590, y: 450))
    pointer.curve(to: NSPoint(x: 562, y: 513), controlPoint1: NSPoint(x: 657, y: 518), controlPoint2: NSPoint(x: 596, y: 527))
    pointer.line(to: NSPoint(x: 626, y: 614))
    pointer.curve(to: NSPoint(x: 591, y: 638), controlPoint1: NSPoint(x: 643, y: 634), controlPoint2: NSPoint(x: 617, y: 650))
    pointer.line(to: NSPoint(x: 532, y: 542))
    pointer.line(to: NSPoint(x: 499, y: 625))
    pointer.close()
    NSGradient(colors: [
        NSColor.white.withAlphaComponent(0.96),
        NSColor(calibratedRed: 0.48, green: 0.91, blue: 1, alpha: 0.92)
    ])!.draw(in: pointer, angle: 135)
    NSColor.white.withAlphaComponent(0.9).setStroke()
    pointer.lineWidth = 7
    pointer.stroke()

    let stand = NSBezierPath()
    stand.lineWidth = 34
    stand.lineCapStyle = .round
    stand.move(to: NSPoint(x: 512, y: 251))
    stand.line(to: NSPoint(x: 512, y: 190))
    stand.move(to: NSPoint(x: 390, y: 174))
    stand.line(to: NSPoint(x: 634, y: 174))
    NSColor(calibratedRed: 0.48, green: 0.72, blue: 0.86, alpha: 1).setStroke()
    stand.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}

for (name, size) in iconSizes {
    guard let data = drawIcon(size: size).representation(using: .png, properties: [:]) else {
        fatalError("Could not encode icon image: \(name)")
    }
    try data.write(to: outputURL.appendingPathComponent(name))
}
