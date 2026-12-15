import AppKit
import SwiftUI

@MainActor
struct QuotaBarStatusLabel: View {
  let mode: QuotaBarDisplayMode
  let codexPercentage: String
  let antigravityPercentage: String
  var codexIcon: NSImage = ProviderIcons.codex
  var antigravityIcon: NSImage = ProviderIcons.antigravity

  var body: some View {
    // MenuBarExtra extracts native label images; SwiftUI frame/resizable is NOT
    // a bound on their intrinsic NSImage size. Supply one already-sized image.
    Image(
      nsImage: QuotaBarNativeLabel.image(
        mode: mode,
        codexPercentage: codexPercentage, antigravityPercentage: antigravityPercentage,
        codexIcon: codexIcon, antigravityIcon: antigravityIcon,
        recordNativeSize: true)
    )
    .renderingMode(.template)
    .accessibilityLabel(accessibilityText)
  }
  private var accessibilityText: String {
    var parts: [String] = []
    if mode.showsCodex { parts.append("Codex \(codexPercentage)") }
    if mode.showsAntigravity { parts.append("Antigravity \(antigravityPercentage)") }
    return parts.joined(separator: " · ")
  }
}

@MainActor
enum QuotaBarNativeLabel {
  static let height: CGFloat = 18
  static let iconSize: CGFloat = 16
  private enum Part {
    case icon(NSImage, CGFloat)
    case text(String, CGFloat, CGFloat)
  }
  static func image(
    mode: QuotaBarDisplayMode, codexPercentage: String,
    antigravityPercentage: String, codexIcon: NSImage, antigravityIcon: NSImage,
    recordNativeSize: Bool = false
  ) -> NSImage {
    let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    var parts: [Part] = []
    var x: CGFloat = 0
    func appendText(_ text: String) {
      let size = (text as NSString).size(withAttributes: attributes)
      parts.append(.text(text, x, size.height))
      x += ceil(size.width)
    }
    func appendProvider(_ icon: NSImage, _ percentage: String) {
      parts.append(.icon(icon, x))
      x += iconSize + 5
      // A future error string must not expand the menu bar either.
      appendText(normalizedPercentage(percentage))
    }
    if mode.showsCodex { appendProvider(codexIcon, codexPercentage) }
    if mode == .both {
      x += 6
      appendText("·")
      x += 6
    }
    if mode.showsAntigravity { appendProvider(antigravityIcon, antigravityPercentage) }
    let size = NSSize(width: ceil(x), height: height)
    // All three modes have a hard native point-size bound, independent of source PNG pixels.
    precondition(size.width > 0 && size.width <= 200 && size.height == 18)
    let image = NSImage(size: size, flipped: false) { _ in
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      let bounds = NSRect(origin: .zero, size: size)
      let context = NSGraphicsContext.current?.cgContext
      context?.beginTransparencyLayer(in: bounds, auxiliaryInfo: nil)
      NSGraphicsContext.current?.imageInterpolation = .high
      for part in parts {
        switch part {
        case .icon(let icon, let position):
          icon.draw(in: NSRect(x: position, y: 1, width: iconSize, height: iconSize))
        case .text(let text, let position, let textHeight):
          (text as NSString).draw(
            at: NSPoint(x: position, y: (height - textHeight) / 2), withAttributes: attributes)
        }
      }
      // Isolate the mask so source-in never tints the menu bar's background.
      NSColor.black.setFill()
      bounds.fill(using: .sourceIn)
      context?.endTransparencyLayer()
      return true
    }
    // One alpha mask: AppKit supplies the same tint/highlight as other menu bar items.
    image.isTemplate = true
    if recordNativeSize {
      UserDefaults.standard.set(Double(size.width), forKey: "menuBarNativeLabelWidth")
      UserDefaults.standard.set(Double(size.height), forKey: "menuBarNativeLabelHeight")
      UserDefaults.standard.set("native-composite", forKey: "menuBarLabelRenderer")
      UserDefaults.standard.set("monochrome-template", forKey: "menuBarIconStyle")
    }
    return image
  }
  private static func normalizedPercentage(_ text: String) -> String {
    if text == "!" || text == "…" { return text }
    let stale = text.hasSuffix("*")
    let value = stale ? String(text.dropLast()) : text
    guard value.hasSuffix("%"), let number = Int(value.dropLast()), (0...100).contains(number)
    else { return "!" }
    return "\(number)%" + (stale ? "*" : "")
  }
}

@MainActor
enum ProviderIcons {
  static let codex = bounded(NSImage(systemSymbolName: "terminal", accessibilityDescription: "Codex") ?? NSImage())
  static let antigravity = load("antigravity-mono", fallback: "a.circle")
  private static func load(_ name: String, fallback: String) -> NSImage {
    if let url = Bundle.main.url(
      forResource: name, withExtension: "png", subdirectory: "ProviderIcons"),
      let image = NSImage(contentsOf: url)
    {
      return bounded(image)
    }
    #if SWIFT_PACKAGE
      if let url = Bundle.module.url(
        forResource: name, withExtension: "png", subdirectory: "ProviderIcons"),
        let image = NSImage(contentsOf: url)
      {
        return bounded(image)
      }
    #endif
    return bounded(NSImage(systemSymbolName: fallback, accessibilityDescription: name) ?? NSImage())
  }
  private static func bounded(_ source: NSImage) -> NSImage {
    let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
      source.draw(in: rect)
      return true
    }
    image.isTemplate = true
    return image
  }
}
