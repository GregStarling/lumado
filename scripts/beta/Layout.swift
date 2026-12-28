import AppKit

// Static Finder backdrop. The movable app, alias and folder are native icons.
let dest = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let ink = NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 1)
let accent = NSColor(srgbRed: 0.114, green: 0.306, blue: 0.847, alpha: 1)
let secondary = NSColor(srgbRed: 0.28, green: 0.33, blue: 0.41, alpha: 1)
for scale in [1, 2] {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 640 * scale, pixelsHigh: 448 * scale, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let ctx = NSGraphicsContext.current!.cgContext
  ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: 640, height: 448).fill()
  func line(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor,
            x: CGFloat? = nil) {
    let style: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
    let s = text as NSString
    let bounds = s.size(withAttributes: style)
    let left = x ?? ((640 - bounds.width) / 2)
    precondition(left >= 14 && left + bounds.width <= 626)
    s.draw(at: NSPoint(x: left, y: 448 - y - bounds.height / 2), withAttributes: style)
  }
  line("Drag Lumado to Applications", y: 42, size: 25, weight: .semibold, color: ink)
  line("Then open Lumado from Applications.", y: 74, size: 15, weight: .regular, color: secondary)
  let arrow = NSBezierPath()
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.lineWidth = 5
  arrow.move(to: .init(x: 266, y: 274))
  arrow.line(to: .init(x: 374, y: 274))
  arrow.move(to: .init(x: 359, y: 289))
  arrow.line(to: .init(x: 374, y: 274))
  arrow.line(to: .init(x: 359, y: 259))
  accent.setStroke()
  arrow.stroke()
  NSColor(srgbRed: 0.87, green: 0.91, blue: 0.91, alpha: 1).setFill()
  NSRect(x: 42, y: 158, width: 556, height: 1).fill()
  line("Trying Lumado for the first time?", y: 344, size: 17, weight: .semibold, color: accent, x: 218)
  line("Open Lumado Guide for a sample capture,", y: 374, size: 14, weight: .regular, color: ink, x: 218)
  line("help with permissions and the source code.", y: 394, size: 14, weight: .regular, color: ink, x: 218)
  NSGraphicsContext.restoreGraphicsState()
  let filename = scale == 1 ? "Install.png" : "Install@2x.png"
  try rep.representation(using: .png, properties: [:])!.write(to: dest.appendingPathComponent(filename))
}
