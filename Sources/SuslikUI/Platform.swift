import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The few places the two apps differ under a shared screen: opening a link, the device's name, colours that follow the
// light and dark look, and what the host app hands the screens (the demo flag, where a key is set). A shared screen
// calls these and never AppKit or UIKit itself (scripts/check_shared_ui.py).

/// What the host app says about this run, set once at launch.
@MainActor public enum AppRun {
  /// The in-process demo backend (`--demo`): no Keychain, no Secure Enclave prompts.
  public static var demo = false
}

public enum Platform {
  /// Opens [url] in the system's handler (the browser, Telegram).
  @MainActor public static func open(_ url: URL) {
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
  }

  /// Whether an app on this device opens [url] (Telegram's tg:// links).
  @MainActor public static func canOpen(_ url: URL) -> Bool {
    #if os(macOS)
    NSWorkspace.shared.urlForApplication(toOpen: url) != nil
    #else
    UIApplication.shared.canOpenURL(url)
    #endif
  }

  /// This device as the server lists it: "Mac · Alex's MacBook Pro", "iPhone · Alex's iPhone".
  @MainActor public static var deviceName: String {
    #if os(macOS)
    "Mac · " + (Host.current().localizedName ?? "Suslik for macOS")
    #else
    "iPhone · " + UIDevice.current.name
    #endif
  }

  /// "Mac" or "iPhone": the words "This Mac" / "this iPhone" in shared screens.
  public static var deviceKind: String {
    #if os(macOS)
    "Mac"
    #else
    "iPhone"
    #endif
  }
}

#if os(macOS)
public typealias PlatformColor = NSColor
#else
public typealias PlatformColor = UIColor
#endif

extension PlatformColor {
  /// Second-rank text: AppKit's secondaryLabelColor, UIKit's secondaryLabel.
  static var secondaryWords: PlatformColor {
    #if os(macOS)
    .secondaryLabelColor
    #else
    .secondaryLabel
    #endif
  }
}

extension Color {
  /// [light] (0xRRGGBB, sRGB) in the light look, [dark] in the dark one.
  static func tone(_ light: UInt32, dark: PlatformColor) -> Color {
    let r = CGFloat(light >> 16 & 0xFF) / 255, g = CGFloat(light >> 8 & 0xFF) / 255, b = CGFloat(light & 0xFF) / 255
    #if os(macOS)
    let l = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : l })
    #else
    let l = UIColor(red: r, green: g, blue: b, alpha: 1)
    return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : l })
    #endif
  }

  /// The system's separator line colour.
  static var separatorLine: Color {
    #if os(macOS)
    Color(nsColor: .separatorColor)
    #else
    Color(uiColor: .separator)
    #endif
  }

  /// The system's second-rank text colour.
  static var secondaryText: Color {
    #if os(macOS)
    Color(nsColor: .secondaryLabelColor)
    #else
    Color(uiColor: .secondaryLabel)
    #endif
  }
}

extension EnvironmentValues {
  /// Opens the key [name] where it is set (the Mac: Settings ▸ Secrets ▸ API Keys); nil where the app has no such page.
  @Entry public var openSecret: ((String) -> Void)? = nil
}

#if os(macOS)
public typealias PlatformImage = NSImage
#else
public typealias PlatformImage = UIImage
#endif

extension PlatformImage {
  /// [cg] at [scale] pixels a point.
  static func of(_ cg: CGImage, scale: CGFloat) -> PlatformImage {
    #if os(macOS)
    NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
    #else
    UIImage(cgImage: cg, scale: scale, orientation: .up)
    #endif
  }

  /// An empty picture [points] square.
  static func blank(_ points: CGFloat) -> PlatformImage {
    #if os(macOS)
    NSImage(size: NSSize(width: points, height: points))
    #else
    UIImage()
    #endif
  }
}

extension Image {
  init(platformImage: PlatformImage) {
    #if os(macOS)
    self.init(nsImage: platformImage)
    #else
    self.init(uiImage: platformImage)
    #endif
  }
}

extension View {
  /// A choice among several (pick the sources to import): a checkbox on the Mac, a switch on the iPhone (it has no
  /// checkboxes).
  @ViewBuilder func choiceToggle() -> some View {
    #if os(macOS)
    toggleStyle(.checkbox)
    #else
    toggleStyle(.switch)
    #endif
  }
}
