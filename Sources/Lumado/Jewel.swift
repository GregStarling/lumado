import SwiftUI

extension Color {
  static let stageInk = Color(red: 0.031, green: 0.061, blue: 0.133)
  static let welcomeText = Color(red: 0.24, green: 0.33, blue: 0.46)
  static let lumadoAccent = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(Color.ice) : NSColor(Color.sapphire)
  })
  static let sapphire = Color(red: 0.125, green: 0.335, blue: 0.846)
  static let commandFill = LinearGradient(
    colors: [Color(red: 0.17, green: 0.39, blue: 0.88), .sapphire],
    startPoint: .top, endPoint: .bottom)
  static let ice = Color(red: 0.52, green: 0.82, blue: 1)
  static let amber = Color(red: 1, green: 0.77, blue: 0.46)
  static let mist = Color(red: 0.71, green: 0.78, blue: 0.88)
}

/// One backdrop behind the content. Only the empty first-run screen uses daylight.
private struct Stage: ViewModifier {
  let welcome: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  func body(content: Content) -> some View {
    content
      .tint(welcome ? .sapphire : .ice)
      .monospacedDigit()
      .background {
        LinearGradient(
          colors: [Color(red: 0.07, green: 0.14, blue: 0.26),
                   .stageInk],
          startPoint: .top, endPoint: .bottom)
          .overlay {
            EllipticalGradient(colors: [Color(red: 0.04, green: 0.52, blue: 1).opacity(0.19), .clear],
                               center: UnitPoint(x: 0.09, y: 0), endRadiusFraction: 0.89)
          }
          .overlay {
            if welcome {
              LinearGradient(colors: [Color(red: 0.87, green: 0.94, blue: 1),
                                      Color(red: 0.98, green: 0.99, blue: 1)],
                             startPoint: .topLeading, endPoint: .bottomTrailing)
            }
          }
          .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: welcome)
          .ignoresSafeArea()
      }
      .environment(\.colorScheme, welcome ? .light : .dark)
  }
}

extension View {
  func lumadoStage(welcome: Bool = false) -> some View {
    modifier(Stage(welcome: welcome))
  }

  func actionDeck() -> some View {
    let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
    return background {
      shape.fill(LinearGradient(colors: [.white.opacity(0.115), .white.opacity(0.048)],
                                startPoint: .top, endPoint: .bottom))
        .overlay(shape.strokeBorder(.primary.opacity(0.13), lineWidth: 0.75))
    }
  }
}

struct Photographer: View {
  private static let image: NSImage? = {
    let file = Bundle.main.url(forResource: "Photographer", withExtension: "png")
      ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Resources/Photographer.png")
    return NSImage(contentsOf: file)
  }()
  let size: CGFloat
  var body: some View {
    if let image = Self.image {
      Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.15), radius: size * 0.035, y: size * 0.035)
        .accessibilityHidden(true)
    } else {
      LumadoMark(size: size)
    }
  }
}


struct DeckButton: ButtonStyle {
  @State private var hovered = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(Color.primary.opacity(configuration.isPressed ? 0.14 : hovered ? 0.075 : 0),
                  in: RoundedRectangle(cornerRadius: 15))
      .onHover { hovered = $0 }
  }
}

struct QuietAction: ButtonStyle {
  @State private var hovered = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .medium))
      .padding(.horizontal, 7).frame(height: 30)
      .background(Color.white.opacity(configuration.isPressed ? 0.16 : hovered ? 0.1 : 0),
                  in: RoundedRectangle(cornerRadius: 8))
      .contentShape(Rectangle())
      .onHover { hovered = $0 }
  }
}

// Keep AppKit's modal responses, key equivalents and accessory focus intact.
extension NSAlert {
  func styleForLumado() {
    window.appearance = NSAppearance(named: .darkAqua)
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
