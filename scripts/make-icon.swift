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

/// Apple macOS HIG rounded-square tile path (22.37% corner radius on 824x824 grid).
func squirclePath(in rect: CGRect, cornerRadius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
}

func drawShadow(_ color: NSColor, offset: NSSize, blur: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color
    shadow.shadowOffset = offset
    shadow.shadowBlurRadius = blur
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size),
        pixelsHigh: Int(size),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    NSGraphicsContext.current?.shouldAntialias = true

    let transform = NSAffineTransform()
    transform.scale(by: size / 1024.0)
    transform.concat()

    // 1. Apple macOS HIG Icon Grid: 824x824 squircle centered in 1024x1024 canvas
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = squirclePath(in: tileRect, cornerRadius: 185)

    // Soft outer Dock drop shadow
    drawShadow(NSColor.black.withAlphaComponent(0.32), offset: NSSize(width: 0, height: -16), blur: 28) {
        NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.19, alpha: 1).setFill()
        tilePath.fill()
    }

    // Tile base gradient (refined Apple midnight-indigo / slate metallic sheen)
    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()

    NSGradient(colorsAndLocations:
        (NSColor(calibratedRed: 0.17, green: 0.25, blue: 0.42, alpha: 1.0), 0.0),
        (NSColor(calibratedRed: 0.10, green: 0.15, blue: 0.28, alpha: 1.0), 0.52),
        (NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.17, alpha: 1.0), 1.0)
    )!.draw(in: tileRect, angle: -90)

    // Subtle top ambient light bloom (gives authentic Apple Big Sur+ depth)
    let topGlow = NSGradient(colors: [
        NSColor(calibratedRed: 0.42, green: 0.68, blue: 1.0, alpha: 0.26),
        NSColor(calibratedRed: 0.42, green: 0.68, blue: 1.0, alpha: 0.0)
    ])!
    topGlow.draw(
        fromCenter: NSPoint(x: 512, y: 860),
        radius: 0,
        toCenter: NSPoint(x: 512, y: 780),
        radius: 520,
        options: [.drawsBeforeStartingLocation]
    )

    // Subtle warm bottom-right Proxmox-inspired ambient bounce
    let warmBounce = NSGradient(colors: [
        NSColor(calibratedRed: 0.96, green: 0.50, blue: 0.18, alpha: 0.18),
        NSColor(calibratedRed: 0.96, green: 0.50, blue: 0.18, alpha: 0.0)
    ])!
    warmBounce.draw(
        fromCenter: NSPoint(x: 740, y: 210),
        radius: 0,
        toCenter: NSPoint(x: 700, y: 260),
        radius: 360,
        options: [.drawsBeforeStartingLocation]
    )

    // 2. Sculpted Apple Studio Display Stand
    let standNeck = NSBezierPath()
    standNeck.move(to: NSPoint(x: 454, y: 344))
    standNeck.line(to: NSPoint(x: 570, y: 344))
    standNeck.line(to: NSPoint(x: 586, y: 234))
    standNeck.line(to: NSPoint(x: 438, y: 234))
    standNeck.close()

    drawShadow(NSColor.black.withAlphaComponent(0.38), offset: NSSize(width: 0, height: -10), blur: 18) {
        NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 0.62, green: 0.66, blue: 0.72, alpha: 1.0), 0.0),
            (NSColor(calibratedRed: 0.86, green: 0.89, blue: 0.93, alpha: 1.0), 0.52),
            (NSColor(calibratedRed: 0.74, green: 0.78, blue: 0.84, alpha: 1.0), 1.0)
        )!.draw(in: standNeck, angle: -90)
    }

    // Stand foot (precision machined aluminum bar)
    let footRect = CGRect(x: 364, y: 214, width: 296, height: 28)
    let footPath = NSBezierPath(roundedRect: footRect, xRadius: 14, yRadius: 14)
    drawShadow(NSColor.black.withAlphaComponent(0.45), offset: NSSize(width: 0, height: -8), blur: 16) {
        NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 0.95, green: 0.97, blue: 0.99, alpha: 1.0), 0.0),
            (NSColor(calibratedRed: 0.80, green: 0.84, blue: 0.89, alpha: 1.0), 0.65),
            (NSColor(calibratedRed: 0.62, green: 0.67, blue: 0.74, alpha: 1.0), 1.0)
        )!.draw(in: footPath, angle: -90)
    }
    NSColor.white.withAlphaComponent(0.55).setStroke()
    footPath.lineWidth = 2
    footPath.stroke()

    // 3. Sculpted Display Housing (Aluminum outer frame)
    let frameRect = CGRect(x: 204, y: 332, width: 616, height: 432)
    let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 56, yRadius: 56)
    drawShadow(NSColor.black.withAlphaComponent(0.48), offset: NSSize(width: 0, height: -22), blur: 34) {
        NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 0.96, green: 0.97, blue: 0.99, alpha: 1.0), 0.0),
            (NSColor(calibratedRed: 0.83, green: 0.86, blue: 0.91, alpha: 1.0), 0.55),
            (NSColor(calibratedRed: 0.68, green: 0.72, blue: 0.79, alpha: 1.0), 1.0)
        )!.draw(in: framePath, angle: -90)
    }

    // Crisp dark glass bezel
    let bezelRect = CGRect(x: 216, y: 344, width: 592, height: 408)
    let bezelPath = NSBezierPath(roundedRect: bezelRect, xRadius: 46, yRadius: 46)
    NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.10, alpha: 1.0).setFill()
    bezelPath.fill()

    // 4. Inner Vibrant Remote Desktop Screen
    let screenRect = CGRect(x: 234, y: 362, width: 556, height: 372)
    let screenPath = NSBezierPath(roundedRect: screenRect, xRadius: 30, yRadius: 30)

    NSGraphicsContext.saveGraphicsState()
    screenPath.addClip()

    // Apple-style Sonoma/Sequoia luminous wallpaper gradient inside display
    NSGradient(colorsAndLocations:
        (NSColor(calibratedRed: 0.10, green: 0.44, blue: 0.94, alpha: 1.0), 0.0),
        (NSColor(calibratedRed: 0.09, green: 0.24, blue: 0.62, alpha: 1.0), 0.52),
        (NSColor(calibratedRed: 0.08, green: 0.13, blue: 0.30, alpha: 1.0), 1.0)
    )!.draw(in: screenRect, angle: -125)

    // Luminous cyan wave glow
    let cyanGlow = NSGradient(colors: [
        NSColor(calibratedRed: 0.24, green: 0.84, blue: 0.98, alpha: 0.65),
        NSColor(calibratedRed: 0.24, green: 0.84, blue: 0.98, alpha: 0.0)
    ])!
    cyanGlow.draw(
        fromCenter: NSPoint(x: 340, y: 690),
        radius: 0,
        toCenter: NSPoint(x: 360, y: 640),
        radius: 320,
        options: [.drawsBeforeStartingLocation]
    )

    // Warm Proxmox orange-amber glow in lower right of screen (brand signature!)
    let orangeGlow = NSGradient(colors: [
        NSColor(calibratedRed: 1.0, green: 0.49, blue: 0.15, alpha: 0.72),
        NSColor(calibratedRed: 1.0, green: 0.38, blue: 0.12, alpha: 0.0)
    ])!
    orangeGlow.draw(
        fromCenter: NSPoint(x: 710, y: 410),
        radius: 0,
        toCenter: NSPoint(x: 680, y: 440),
        radius: 300,
        options: [.drawsBeforeStartingLocation]
    )

    // Subtle frosted glass virtual desktop window inside the screen (symbolizes remote VM session)
    let backCardRect = CGRect(x: 294, y: 422, width: 320, height: 220)
    let backCard = NSBezierPath(roundedRect: backCardRect, xRadius: 24, yRadius: 24)
    NSColor.white.withAlphaComponent(0.16).setFill()
    backCard.fill()
    NSColor.white.withAlphaComponent(0.32).setStroke()
    backCard.lineWidth = 2.5
    backCard.stroke()

    let frontCardRect = CGRect(x: 382, y: 452, width: 350, height: 234)
    let frontCard = NSBezierPath(roundedRect: frontCardRect, xRadius: 26, yRadius: 26)
    drawShadow(NSColor.black.withAlphaComponent(0.28), offset: NSSize(width: 0, height: -10), blur: 20) {
        NSGradient(colors: [
            NSColor.white.withAlphaComponent(0.34),
            NSColor.white.withAlphaComponent(0.16)
        ])!.draw(in: frontCard, angle: -90)
    }
    NSColor.white.withAlphaComponent(0.55).setStroke()
    frontCard.lineWidth = 2.5
    frontCard.stroke()

    // macOS traffic-light dots on the frosted remote window
    let dotY: CGFloat = 656
    let dotRadius: CGFloat = 8.5
    let dotColors: [NSColor] = [
        NSColor(calibratedRed: 1.0, green: 0.37, blue: 0.34, alpha: 0.95),
        NSColor(calibratedRed: 1.0, green: 0.74, blue: 0.18, alpha: 0.95),
        NSColor(calibratedRed: 0.16, green: 0.79, blue: 0.26, alpha: 0.95)
    ]
    for (idx, color) in dotColors.enumerated() {
        let cx = 414 + CGFloat(idx) * 26
        let dot = NSBezierPath(ovalIn: CGRect(x: cx - dotRadius, y: dotY - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
        color.setFill()
        dot.fill()
    }

    // Minimalist Proxmox-inspired chevron / connection glyph inside the front window
    let chevronLeft = NSBezierPath()
    chevronLeft.lineWidth = 20
    chevronLeft.lineCapStyle = .round
    chevronLeft.lineJoinStyle = .round
    chevronLeft.move(to: NSPoint(x: 494, y: 604))
    chevronLeft.line(to: NSPoint(x: 540, y: 556))
    chevronLeft.line(to: NSPoint(x: 494, y: 508))
    NSColor.white.withAlphaComponent(0.95).setStroke()
    chevronLeft.stroke()

    let chevronRight = NSBezierPath()
    chevronRight.lineWidth = 20
    chevronRight.lineCapStyle = .round
    chevronRight.lineJoinStyle = .round
    chevronRight.move(to: NSPoint(x: 620, y: 604))
    chevronRight.line(to: NSPoint(x: 574, y: 556))
    chevronRight.line(to: NSPoint(x: 620, y: 508))
    NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.24, alpha: 0.98).setStroke()
    chevronRight.stroke()

    // Diagonal Apple glass specular reflection across upper-left of display
    let sheen = NSBezierPath()
    sheen.move(to: NSPoint(x: 234, y: 734))
    sheen.line(to: NSPoint(x: 600, y: 734))
    sheen.line(to: NSPoint(x: 390, y: 362))
    sheen.line(to: NSPoint(x: 234, y: 362))
    sheen.close()
    NSGradient(colors: [
        NSColor.white.withAlphaComponent(0.16),
        NSColor.white.withAlphaComponent(0.02)
    ])!.draw(in: sheen, angle: -65)

    NSGraphicsContext.restoreGraphicsState()

    // Subtle inner rim highlight on the aluminum frame
    NSColor.white.withAlphaComponent(0.65).setStroke()
    framePath.lineWidth = 2.5
    framePath.stroke()

    // Subtle inner rim highlight on the squircle tile (Apple icon signature border)
    let innerBorder = squirclePath(in: tileRect.insetBy(dx: 2, dy: 2), cornerRadius: 183)
    NSColor.white.withAlphaComponent(0.22).setStroke()
    innerBorder.lineWidth = 3.5
    innerBorder.stroke()

    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}

for (name, size) in iconSizes {
    guard let data = drawIcon(size: size).representation(using: .png, properties: [:]) else {
        fatalError("Could not encode icon image: \(name)")
    }
    try data.write(to: outputURL.appendingPathComponent(name))
}
