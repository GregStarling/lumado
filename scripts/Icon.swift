import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = size * scale
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(side) / 48, y: CGFloat(side) / 48)
    let bg = NSBezierPath(
      roundedRect: NSRect(x: 3, y: 3, width: 42, height: 42), xRadius: 10, yRadius: 10)
    NSGradient(
      starting: NSColor(srgbRed: 0.04, green: 0.64, blue: 0.56, alpha: 1),
      ending: NSColor(srgbRed: 0.01, green: 0.28, blue: 0.30, alpha: 1))!.draw(in: bg, angle: -70)
    ctx.translateBy(x: 24, y: 24)
    let corners = NSBezierPath()
    corners.lineWidth = 2.8
    corners.lineCapStyle = .round
    for sign in [-1.0, 1.0] {
      corners.move(to: NSPoint(x: sign * 4, y: sign * -13))
      corners.line(to: NSPoint(x: sign * 9, y: sign * -13))
      corners.curve(
        to: NSPoint(x: sign * 13, y: sign * -9),
        controlPoint1: NSPoint(x: sign * 12, y: sign * -13),
        controlPoint2: NSPoint(x: sign * 13, y: sign * -12))
      corners.line(to: NSPoint(x: sign * 13, y: sign * -4))
    }
    NSColor(srgbRed: 0.58, green: 0.99, blue: 0.89, alpha: 1).setStroke()
    corners.stroke()
    let star = NSBezierPath()
    star.move(to: NSPoint(x: 0, y: 15))
    for _ in 0..<4 {
      star.curve(
        to: NSPoint(x: 15, y: 0), controlPoint1: NSPoint(x: 1.8, y: 4.7),
        controlPoint2: NSPoint(x: 4.7, y: 1.8))
      star.transform(using: AffineTransform(rotationByDegrees: 90))
    }
    star.close()
    NSColor.white.setFill()
    star.fill()
    NSGraphicsContext.restoreGraphicsState()
    let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: dir.appendingPathComponent(filename))
  }
}
