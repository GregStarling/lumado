import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
guard let mark = NSImage(contentsOfFile: "Resources/Photographer.png") else {
  fatalError("Cannot render the Lumado mark")
}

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
    ctx.interpolationQuality = .high
    // Match the macOS squircle footprint (~81%) with an authentic Dock drop shadow.
    ctx.scaleBy(x: CGFloat(side) / 100.0, y: CGFloat(side) / 100.0)

    let squircleRect = NSRect(x: 9.5, y: 9.5, width: 81, height: 81)
    let squircle = NSBezierPath(roundedRect: squircleRect, xRadius: 18.5, yRadius: 18.5)

    NSGraphicsContext.saveGraphicsState()
    if size >= 32 {
      let shadow = NSShadow()
      shadow.shadowColor = NSColor(srgbRed: 0.03, green: 0.10, blue: 0.30, alpha: 0.34)
      shadow.shadowBlurRadius = 5.5
      shadow.shadowOffset = NSSize(width: 0, height: -2.4)
      shadow.set()
    }
    NSColor(srgbRed: 0.14, green: 0.52, blue: 0.96, alpha: 1).setFill()
    squircle.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    squircle.addClip()
    // Seamless Lumado sky-to-sapphire gradient behind the full-bleed close-up portrait.
    NSGradient(
      colorsAndLocations:
        (NSColor(srgbRed: 0.24, green: 0.62, blue: 0.98, alpha: 1), 0.0),
      (NSColor(srgbRed: 0.10, green: 0.44, blue: 0.88, alpha: 1), 0.55),
      (NSColor(srgbRed: 0.06, green: 0.25, blue: 0.68, alpha: 1), 1.0)
    )!.draw(in: squircleRect, angle: -85)

    // Ultra close-up full-bleed framing so eyes, beak, and camera lens fill the squircle.
    let artSize: CGFloat = 128
    let artRect = NSRect(x: 50 - artSize / 2, y: -15, width: artSize, height: artSize)
    mark.draw(in: artRect)

    let innerRim = NSBezierPath(
      roundedRect: squircleRect.insetBy(dx: 0.75, dy: 0.75), xRadius: 17.8, yRadius: 17.8)
    NSColor.white.withAlphaComponent(0.28).setStroke()
    innerRim.lineWidth = 1.2
    innerRim.stroke()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: dir.appendingPathComponent(filename))
  }
}
