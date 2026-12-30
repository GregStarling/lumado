import AppKit

// Static Finder backdrop. The movable app, alias and folder are native icons.
let dest = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let width: CGFloat = 640
let height: CGFloat = 448

let skyStart = NSColor(srgbRed: 0.87, green: 0.94, blue: 1.0, alpha: 1)
let skyMid = NSColor(srgbRed: 0.94, green: 0.975, blue: 1.0, alpha: 1)
let skyEnd = NSColor(srgbRed: 0.985, green: 0.992, blue: 1.0, alpha: 1)
let ink = NSColor(srgbRed: 0.031, green: 0.061, blue: 0.133, alpha: 1)
let secondary = NSColor(srgbRed: 0.24, green: 0.33, blue: 0.46, alpha: 1)
let sapphire = NSColor(srgbRed: 0.125, green: 0.335, blue: 0.846, alpha: 1)
let actionBlue = NSColor(srgbRed: 0.06, green: 0.31, blue: 0.70, alpha: 1)

func roundedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
  let base = NSFont.systemFont(ofSize: size, weight: weight)
  guard let desc = base.fontDescriptor.withDesign(.rounded),
    let font = NSFont(descriptor: desc, size: size)
  else { return base }
  return font
}

/// Convert top-down Finder coordinates (used by dmgbuild layout.py) to AppKit bottom-up coordinates.
func topRect(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> NSRect {
  NSRect(x: x, y: height - y - h, width: w, height: h)
}

for scale in [1, 2] {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(width) * scale, pixelsHigh: Int(height) * scale,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let ctx = NSGraphicsContext.current!.cgContext
  ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))

  // 1. Lumado sky gradient canvas with soft radial highlights.
  let bg = NSGradient(colorsAndLocations: (skyStart, 0.0), (skyMid, 0.55), (skyEnd, 1.0))!
  bg.draw(from: NSPoint(x: 0, y: height), to: NSPoint(x: width, y: 0), options: [])

  if let glow = NSGradient(colors: [
    sapphire.withAlphaComponent(0.10), sapphire.withAlphaComponent(0.0),
  ]) {
    glow.draw(
      fromCenter: NSPoint(x: 320, y: height - 180), radius: 10,
      toCenter: NSPoint(x: 320, y: height - 180), radius: 240, options: [])
  }

  func drawShadow(color: NSColor, blur: CGFloat, y: CGFloat, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: y)
    shadow.set()
    body()
    NSGraphicsContext.restoreGraphicsState()
  }

  func line(
    _ text: String, y: CGFloat, font: NSFont, color: NSColor, x: CGFloat? = nil
  ) {
    let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let s = text as NSString
    let bounds = s.size(withAttributes: style)
    let left = x ?? ((width - bounds.width) / 2)
    precondition(left >= 14 && left + bounds.width <= width - 14)
    s.draw(at: NSPoint(x: left, y: height - y - bounds.height / 2), withAttributes: style)
  }

  // 2. Crisp rounded header.
  line(
    "Drag Lumado to Applications", y: 40,
    font: roundedFont(size: 25, weight: .bold), color: ink)
  line(
    "Then open Lumado from Applications.", y: 71,
    font: NSFont.systemFont(ofSize: 14, weight: .regular), color: secondary)

  // 3. Left source tile (behind Lumado.app at top-down 146, 174).
  let leftPad = topRect(x: 68, y: 112, w: 156, h: 146)
  let leftPath = NSBezierPath(roundedRect: leftPad, xRadius: 22, yRadius: 22)
  drawShadow(color: actionBlue.withAlphaComponent(0.11), blur: 14, y: -4) {
    NSColor.white.withAlphaComponent(0.84).setFill()
    leftPath.fill()
  }
  NSColor.white.withAlphaComponent(0.95).setStroke()
  leftPath.lineWidth = 1.25
  leftPath.stroke()
  let leftOuter = NSBezierPath(roundedRect: leftPad.insetBy(dx: 0.5, dy: 0.5), xRadius: 22, yRadius: 22)
  sapphire.withAlphaComponent(0.14).setStroke()
  leftOuter.lineWidth = 1
  leftOuter.stroke()

  // 4. Right drop-target well (behind Applications symlink at top-down 494, 174).
  let rightPad = topRect(x: 416, y: 112, w: 156, h: 146)
  let rightPath = NSBezierPath(roundedRect: rightPad, xRadius: 22, yRadius: 22)
  drawShadow(color: actionBlue.withAlphaComponent(0.08), blur: 12, y: -3) {
    NSColor.white.withAlphaComponent(0.58).setFill()
    rightPath.fill()
  }
  sapphire.withAlphaComponent(0.055).setFill()
  rightPath.fill()
  let dashed = NSBezierPath(roundedRect: rightPad.insetBy(dx: 1.5, dy: 1.5), xRadius: 20.5, yRadius: 20.5)
  dashed.lineWidth = 1.75
  dashed.setLineDash([6, 5], count: 2, phase: 0)
  sapphire.withAlphaComponent(0.45).setStroke()
  dashed.stroke()

  // 5. Sleek directional flow cue between source and Applications drop well (at top-down y = 185).
  let arrowY = height - 184
  // Subtle trailing motion dots + circular sapphire badge holding a crisp white arrow.
  for (dotX, radius, alpha): (CGFloat, CGFloat, CGFloat) in [
    (254, 2.5, 0.28), (269, 3.0, 0.48), (285, 3.5, 0.72),
  ] {
    sapphire.withAlphaComponent(alpha).setFill()
    NSBezierPath(
      ovalIn: NSRect(x: dotX - radius, y: arrowY - radius, width: radius * 2, height: radius * 2)
    ).fill()
  }
  let pill = NSRect(x: 304, y: arrowY - 22, width: 78, height: 44)
  let pillPath = NSBezierPath(roundedRect: pill, xRadius: 22, yRadius: 22)
  drawShadow(color: actionBlue.withAlphaComponent(0.28), blur: 12, y: -4) {
    sapphire.setFill()
    pillPath.fill()
  }
  NSGraphicsContext.saveGraphicsState()
  pillPath.addClip()
  let pillFill = NSGradient(
    starting: NSColor(srgbRed: 0.16, green: 0.40, blue: 0.90, alpha: 1),
    ending: sapphire)!
  pillFill.draw(in: pill, angle: -90)
  NSGraphicsContext.restoreGraphicsState()
  NSColor.white.withAlphaComponent(0.25).setStroke()
  let pillStroke = NSBezierPath(roundedRect: pill.insetBy(dx: 0.75, dy: 0.75), xRadius: 21.25, yRadius: 21.25)
  pillStroke.lineWidth = 1
  pillStroke.stroke()

  let chevron = NSBezierPath()
  chevron.lineCapStyle = .round
  chevron.lineJoinStyle = .round
  chevron.lineWidth = 3.2
  chevron.move(to: NSPoint(x: 326, y: arrowY))
  chevron.line(to: NSPoint(x: 358, y: arrowY))
  chevron.move(to: NSPoint(x: 347, y: arrowY + 10))
  chevron.line(to: NSPoint(x: 359, y: arrowY))
  chevron.line(to: NSPoint(x: 347, y: arrowY - 10))
  NSColor.white.setStroke()
  chevron.stroke()

  // 6. Bottom frosted card framing the Lumado Guide folder (top-down 124, 354) and copy.
  let guideCard = topRect(x: 42, y: 290, w: 556, h: 142)
  let guidePath = NSBezierPath(roundedRect: guideCard, xRadius: 18, yRadius: 18)
  drawShadow(color: actionBlue.withAlphaComponent(0.08), blur: 12, y: -3) {
    NSColor.white.withAlphaComponent(0.76).setFill()
    guidePath.fill()
  }
  sapphire.withAlphaComponent(0.14).setStroke()
  guidePath.lineWidth = 1
  guidePath.stroke()

  // Vertical subtle divider inside the guide card separating folder icon from callout text.
  sapphire.withAlphaComponent(0.12).setFill()
  topRect(x: 204, y: 314, w: 1, h: 94).fill()

  line(
    "Trying Lumado for the first time?", y: 336,
    font: roundedFont(size: 16.5, weight: .semibold), color: sapphire, x: 226)
  line(
    "Open Lumado Guide for a sample capture,", y: 364,
    font: NSFont.systemFont(ofSize: 13.5, weight: .regular), color: secondary, x: 226)
  line(
    "permissions help, and the source code.", y: 384,
    font: NSFont.systemFont(ofSize: 13.5, weight: .regular), color: secondary, x: 226)

  NSGraphicsContext.restoreGraphicsState()
  let filename = scale == 1 ? "Install.png" : "Install@2x.png"
  try rep.representation(using: .png, properties: [:])!.write(to: dest.appendingPathComponent(filename))
}
