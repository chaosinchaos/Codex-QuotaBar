import AppKit
import SwiftUI

@main @MainActor
struct MenuBarPreview {
  static func main() throws {
    _ = NSApplication.shared
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let destination = URL(fileURLWithPath: CommandLine.arguments[2])
    let codex = ProviderIcons.codex
    let agy = NSImage(contentsOf: root.appendingPathComponent("antigravity-mono.png"))!
    for dark in [false, true] {
      let view = QuotaBarStatusLabel(
        mode: .both, codexPercentage: "97%", antigravityPercentage: "98%", codexIcon: codex,
        antigravityIcon: agy
      )
      .foregroundStyle(dark ? .white : .black)
      .padding(10).background(dark ? Color(white: 0.15) : .white)
      .environment(\.colorScheme, dark ? .dark : .light)
      let renderer = ImageRenderer(content: view)
      renderer.scale = 3
      guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
        let rep = NSBitmapImageRep(data: tiff),
        let png = rep.representation(using: .png, properties: [:])
      else { preconditionFailure("preview render failed") }
      try png.write(
        to: destination.appendingPathComponent(dark ? "menubar-dark.png" : "menubar-light.png"))
      print("PREVIEW \(dark ? "dark" : "light") \(image.size.width)x\(image.size.height)")
    }
  }
}
