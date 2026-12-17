// Draws the 1024x1024 app icon. Usage: swift scripts/make-icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    // macOS icon grid: an 824-point rounded square on a 1024 canvas
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Sky-to-teal background
    NSGradient(colors: [
        NSColor(red: 0.24, green: 0.67, blue: 0.89, alpha: 1),
        NSColor(red: 0.13, green: 0.44, blue: 0.69, alpha: 1),
    ])!.draw(in: shape, angle: -90)

    let center = NSPoint(x: 512, y: 500)
    let radius: CGFloat = 250

    // Outer timer ring
    let ring = NSBezierPath(ovalIn: NSRect(
        x: center.x - radius,
        y: center.y - radius,
        width: radius * 2,
        height: radius * 2
    ))
    NSColor.white.withAlphaComponent(0.22).setStroke()
    ring.lineWidth = 44
    ring.stroke()

    // Active recess arc (12 o'clock clockwise 120 degrees)
    let arc = NSBezierPath()
    arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: -30, clockwise: true)
    NSColor.white.setStroke()
    arc.lineWidth = 44
    arc.lineCapStyle = .round
    arc.stroke()

    // Top crown button
    let crown = NSBezierPath(roundedRect: NSRect(x: center.x - 54, y: center.y + radius + 54, width: 108, height: 36), xRadius: 18, yRadius: 18)
    NSColor.white.setFill()
    crown.fill()

    // Pause bars inside the ring
    let barWidth: CGFloat = 54
    let barHeight: CGFloat = 176
    let gap: CGFloat = 52
    let leftBar = NSBezierPath(roundedRect: NSRect(
        x: center.x - gap / 2 - barWidth,
        y: center.y - barHeight / 2,
        width: barWidth,
        height: barHeight
    ), xRadius: 20, yRadius: 20)
    let rightBar = NSBezierPath(roundedRect: NSRect(
        x: center.x + gap / 2,
        y: center.y - barHeight / 2,
        width: barWidth,
        height: barHeight
    ), xRadius: 20, yRadius: 20)
    NSColor.white.setFill()
    leftBar.fill()
    rightBar.fill()

    return true
}

let rep = NSBitmapImageRep(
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
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
