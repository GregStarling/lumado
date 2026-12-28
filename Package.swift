// swift-tools-version: 5.10

import Foundation
import PackageDescription

let path = ".build/vendor/Sparkle.xcframework"
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let updater = FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
let package = Package(
  name: "Lumado", platforms: [.macOS("15.0")],
  products: [.executable(name: "Lumado", targets: ["Lumado"])],
  targets: [
    .executableTarget(name: "Lumado", dependencies: updater ? ["Sparkle"] : []),
    .testTarget(name: "LumadoTests", dependencies: ["Lumado"]),
  ] + (updater ? [.binaryTarget(name: "Sparkle", path: path)] : []))
