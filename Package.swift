// swift-tools-version: 5.10

import Foundation
import PackageDescription

let path = ".build/vendor/Sparkle.xcframework"
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let updater = FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
let package = Package(
  name: "Glint", platforms: [.macOS("15.0")],
  products: [.executable(name: "Glint", targets: ["Glint"])],
  targets: [
    .executableTarget(name: "Glint", dependencies: updater ? ["Sparkle"] : []),
    .testTarget(name: "GlintTests", dependencies: ["Glint"]),
  ] + (updater ? [.binaryTarget(name: "Sparkle", path: path)] : []))
