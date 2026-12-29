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
    let inset = (CGFloat(side) * 0.04).rounded()
    mark.draw(in: NSRect(x: 0, y: 0, width: side, height: side).insetBy(dx: inset, dy: inset))
    NSGraphicsContext.restoreGraphicsState()
    let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: dir.appendingPathComponent(filename))
  }
}
