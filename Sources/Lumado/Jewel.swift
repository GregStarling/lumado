import SwiftUI

extension Color {
  static let skyStart = Color(red: 0.87, green: 0.94, blue: 1)
  static let skyEnd = Color(red: 0.98, green: 0.99, blue: 1)
  static let stageInk = Color(red: 0.031, green: 0.061, blue: 0.133)
  static let secondaryInk = Color(red: 0.24, green: 0.33, blue: 0.46)
  static let actionBlue = Color(red: 0.06, green: 0.31, blue: 0.70)
  static let reviewInk = Color(red: 0.57, green: 0.26, blue: 0.028)
  static let sapphire = Color(red: 0.125, green: 0.335, blue: 0.846)
  static let commandFill = LinearGradient(
    colors: [Color(red: 0.145, green: 0.375, blue: 0.88), .sapphire],
    startPoint: .top, endPoint: .bottom)
  static let amber = Color(red: 1, green: 0.77, blue: 0.46)
}

/// The same pale blue behind the launcher, workspace, sheets, and floating controls.
extension View {
  func lumadoStage() -> some View {
    tint(Color.sapphire)
      .monospacedDigit()
      .foregroundStyle(Color.stageInk)
      .background {
        LinearGradient(
          colors: [.skyStart, .skyEnd], startPoint: .topLeading, endPoint: .bottomTrailing
        ).ignoresSafeArea()
      }
      .environment(\.colorScheme, .light)
  }

  @ViewBuilder
  func sharedPreview(_ id: String?, in space: Namespace.ID?) -> some View {
    if let id, let space {
      matchedGeometryEffect(id: id, in: space)
    } else {
      self
    }
  }

  // Draw outside the capture so even its first and last pixels stay legible.
  func captureEdge(radius: CGFloat = 0) -> some View {
    background {
      RoundedRectangle(cornerRadius: radius, style: .continuous)
        .strokeBorder(Color.secondaryInk.opacity(0.24), lineWidth: 1)
        .padding(-1)
        .shadow(color: Color.stageInk.opacity(0.27), radius: 2)
        .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  func actionStyle(primary: Bool) -> some View {
    if primary {
      buttonStyle(PrimaryAction())
    } else {
      buttonStyle(QuietAction())
    }
  }

  func commandSurface(radius: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return background {
      shape.fill(Color.commandFill)
        .overlay(
          shape.strokeBorder(
            LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .center),
            lineWidth: 1)
        )
        .shadow(color: Color.actionBlue.opacity(0.2), radius: 3, y: 2)
    }
  }

  func searchSurface(focused: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    return background(.white.opacity(0.75), in: shape)
      .overlay {
        shape.strokeBorder(
          focused ? Color.sapphire : Color.actionBlue.opacity(0.22),
          lineWidth: focused ? 1.5 : 0.75
        ).allowsHitTesting(false)
      }
  }

  func actionDeck() -> some View {
    let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
    return background {
      shape.fill(
        LinearGradient(
          colors: [.white.opacity(0.79), .white.opacity(0.42)],
          startPoint: .top, endPoint: .bottom)
      )
      .overlay(shape.strokeBorder(Color.actionBlue.opacity(0.14), lineWidth: 0.75))
      .shadow(color: Color.actionBlue.opacity(0.075), radius: 6, y: 3)
    }
  }
}

// AppKit draws these overlays over the actual desktop. Only the readouts use our gradient.
@MainActor enum SelectionOverlay {
  static let ink = NSColor(Color.stageInk)
  private static let blue = NSColor(Color.sapphire)
  private static let sky = NSGradient(starting: NSColor(Color.skyStart), ending: NSColor(Color.skyEnd))!

  static func plate(_ rect: CGRect) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
    ink.withAlphaComponent(0.45).setStroke()
    path.lineWidth = 2
    path.stroke()
    path.addClip()
    sky.draw(from: CGPoint(x: rect.minX, y: rect.maxY),
             to: CGPoint(x: rect.maxX, y: rect.minY), options: [])
  }

  static func outline(_ rect: CGRect) {
    guard !rect.isEmpty else { return }
    blue.setStroke()
    let outside = NSBezierPath(rect: rect.insetBy(dx: -1.5, dy: -1.5))
    outside.lineWidth = 2
    outside.stroke()
    NSColor.white.setStroke()
    NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5)).stroke()
  }
}

struct LumadoMark: View {
  static let mark: NSImage = {
    let file =
      Bundle.main.url(forResource: "Photographer", withExtension: "png")
      ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Resources/Photographer.png")
    return NSImage(contentsOf: file) ?? NSImage(named: NSImage.applicationIconName)!
  }()
  let size: CGFloat
  var body: some View {
    Image(nsImage: Self.mark).resizable().interpolation(.high).scaledToFit()
      .frame(width: size, height: size)
      .shadow(color: Color.actionBlue.opacity(0.15), radius: size * 0.032, y: size * 0.03)
      .accessibilityHidden(true)
  }
}

struct LumadoWordmark: View {
  var body: some View {
    HStack(spacing: 4) {
      LumadoMark(size: 32)
      Text("Lumado").font(.system(size: 21, weight: .bold, design: .rounded))
        .tracking(-0.35)
    }.frame(height: 30)
  }
}

struct SkyForm: FormStyle {
  func makeBody(configuration: Configuration) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 17) {
        Group(sections: configuration.content) { sections in
          ForEach(sections) { section in
            VStack(alignment: .leading, spacing: 13) {
              if !section.header.isEmpty {
                section.header.font(.system(size: 17, weight: .semibold, design: .rounded))
              }
              section.content
              section.footer
              if section.id != sections.last?.id { Divider() }
            }
          }
        }
      }.padding(24)
    }
  }
}

struct SkyCheckbox: ToggleStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: 6) {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        shape.fill(configuration.isOn ? Color.actionBlue : .white.opacity(0.75))
          .overlay {
            if configuration.isOn {
              Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
            } else {
              shape.strokeBorder(Color.secondaryInk.opacity(0.68), lineWidth: 1)
            }
          }
          .frame(width: 16, height: 16)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isOn)
        configuration.label
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .opacity(enabled ? 1 : 0.72)
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
    }
  }
}

struct DeckButton: ButtonStyle {
  @State private var hovered = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(
        Color.primary.opacity(configuration.isPressed ? 0.14 : hovered ? 0.075 : 0),
        in: RoundedRectangle(cornerRadius: 15)
      )
      .onHover { hovered = $0 }
  }
}

struct QuietAction: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .medium))
      .foregroundStyle(Color.secondaryInk)
      .opacity(enabled ? 1 : 0.54)
      .padding(.horizontal, 7).frame(height: 30)
      .background(
        Color.sapphire.opacity(configuration.isPressed ? 0.14 : hovered && enabled ? 0.07 : 0),
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contentShape(Rectangle())
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: hovered)
  }
}

// Keep AppKit's modal responses, key equivalents and accessory focus intact.
extension NSAlert {
  func styleForLumado() {
    if alertStyle != .critical { icon = LumadoMark.mark }
    window.appearance = NSAppearance(named: .aqua)
    layout()
    guard let content = window.contentView else { return }
    let backdrop = NSHostingView(rootView: Color.clear.lumadoStage().accessibilityHidden(true))
    backdrop.sizingOptions = []
    backdrop.frame = content.bounds
    backdrop.autoresizingMask = [.width, .height]
    content.addSubview(backdrop, positioned: .below, relativeTo: nil)
  }

  @discardableResult func runLumadoModal() -> NSApplication.ModalResponse {
    styleForLumado()
    return runModal()
  }
}
