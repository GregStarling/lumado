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
    // Match the macOS icon footprint. Without a base macOS shrinks the art onto gray.
    ctx.scaleBy(x: CGFloat(side) / 100, y: CGFloat(side) / 100)
    let base = NSBezierPath(
      roundedRect: NSRect(x: 8, y: 8, width: 84, height: 84), xRadius: 19, yRadius: 19)
    NSGradient(
      starting: NSColor(srgbRed: 0.965, green: 0.99, blue: 1, alpha: 1),
      ending: NSColor(srgbRed: 0.72, green: 0.875, blue: 1, alpha: 1)
    )!.draw(in: base, angle: -74)
    // Keep the lens readable at Finder list sizes and leave room below the feet in the Dock.
    let margin: CGFloat = size <= 32 ? 10 : 13
    let artwork = NSRect(x: 0, y: 0, width: 100, height: 100).insetBy(dx: margin, dy: margin)
    mark.draw(in: artwork)
    NSGraphicsContext.restoreGraphicsState()
    let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: dir.appendingPathComponent(filename))
  }
}
