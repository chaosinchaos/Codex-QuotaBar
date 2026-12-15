import AppKit
import SwiftUI

@main @MainActor
struct NativeMenuBarLabelTests {
  static func main() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let out = URL(fileURLWithPath: CommandLine.arguments[2])
    let codex = ProviderIcons.codex.copy() as! NSImage
    let agy = NSImage(contentsOf: root.appendingPathComponent("antigravity-mono.png"))!
    // Deliberately huge source logical dimensions reproduce the original failure input.
    codex.size = NSSize(width: 4096, height: 4096)
    agy.size = NSSize(width: 2048, height: 2048)
    var checks = 0
    for mode in QuotaBarDisplayMode.allCases {
      for dark in [false, true] {
        let image = QuotaBarNativeLabel.image(
          mode: mode, codexPercentage: "97%", antigravityPercentage: "98%", codexIcon: codex,
          antigravityIcon: agy)
        precondition(image.size.height == 18 && image.size.width <= 200)
        checks += 1
        precondition(image.isTemplate); checks += 1
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = item.button!
        button.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        button.imagePosition = .imageOnly
        button.image = image
        button.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        precondition(button.image!.size == image.size)
        checks += 1
        precondition(button.image!.isTemplate); checks += 1
        precondition(button.bounds.width > 0 && button.bounds.width <= 220)
        checks += 1
        precondition(button.bounds.height > 0 && button.bounds.height <= 40)
        checks += 1
        guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:])
        else { preconditionFailure("native image could not be rasterized") }
        for y in 0..<bitmap.pixelsHigh {
          for x in 0..<bitmap.pixelsWide {
            guard let color = bitmap.colorAt(x:x, y:y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.05 else { continue }
            precondition(abs(color.redComponent-color.greenComponent) < 0.02 && abs(color.greenComponent-color.blueComponent) < 0.02)
          }
        }
        checks += 1
        precondition((bitmap.colorAt(x:0, y:0)?.alphaComponent ?? 1) < 0.05)
        checks += 1
        try png.write(
          to: out.appendingPathComponent("native-\(mode.rawValue)-\(dark ? "dark" : "light").png"))
        print(
          "NATIVE \(mode.rawValue) \(dark ? "dark" : "light") image=\(image.size.width)x\(image.size.height) button=\(button.bounds.width)x\(button.bounds.height) appearance=\(button.effectiveAppearance.name.rawValue)"
        )
      }
    }
    for invalid in [
      String(repeating: "W", count: 500), "WWWWWWWW", "100000%", "-3%", "error", "…", "!", "100%*",
    ] {
      let image = QuotaBarNativeLabel.image(
        mode: .both, codexPercentage: invalid, antigravityPercentage: invalid, codexIcon: codex,
        antigravityIcon: agy)
      precondition(image.size.height == 18 && image.size.width <= 200)
      checks += 1
    }
    print("PASS: \(checks) native image/button bounds checks; no quota or model requests")
    app.setActivationPolicy(.prohibited)
  }
}
