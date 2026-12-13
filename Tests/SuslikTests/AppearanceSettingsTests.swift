import AppKit
import SuslikUI
import SwiftUI
import Testing
@testable import Suslik

// feature: settings.appearance
@MainActor @Suite(.serialized) struct AppearanceSettingsTests {
  @Test func linksOpenTheAppearancePage() {
    for page in ["appearance", "themes", "chats", "text-size"] { #expect(SettingsTab(page: page) == .appearance, "\(page)") }
    #expect(SettingsTab(page: "general") == .general)
    #expect(SettingsTab(page: "interface") == .general)
  }

  @Test func theStoredLookAndWhatItGivesTheApp() throws {
    let d = try #require(UserDefaults(suiteName: "appearance-\(UUID().uuidString)"))
    #expect(AppAppearance.stored(d) == .system, "nothing chosen: the Mac's own")
    d.set("dark", forKey: AppAppearance.key)
    #expect(AppAppearance.stored(d) == .dark)
    d.set("sepia", forKey: AppAppearance.key)
    #expect(AppAppearance.stored(d) == .system, "an unknown value is the Mac's own")
    #expect(AppAppearance.system.appearance == nil)
    #expect(AppAppearance.light.appearance?.name == .aqua)
    #expect(AppAppearance.dark.appearance?.name == .darkAqua)
  }

  /// The page shows all of itself at its height with the sample at the largest text size, light and dark.
  @Test func thePageFitsItsContentAtTheLargestTextSize() async throws {
    let kept = UserDefaults.standard.object(forKey: TextSize.key)
    defer { if let kept { UserDefaults.standard.set(kept, forKey: TextSize.key) } else { UserDefaults.standard.removeObject(forKey: TextSize.key) } }
    var needed: CGFloat = 0
    for scale in [1.0, TextSize.range.upperBound] {
      UserDefaults.standard.set(scale, forKey: TextSize.key)
      for look in [NSAppearance.Name.aqua, .darkAqua] {
        let tall = AppearanceSettings().formStyle(.grouped).frame(width: 640, height: 1400, alignment: .top)
        let rep = try #require(await Offscreen.draw(tall, size: NSSize(width: 640, height: 1400), look: look, settle: 0.5))
        needed = max(needed, LocalLifecycleTests.inkBottom(rep))
      }
    }
    #expect(needed > 300, "the page drew (content ends at \(needed))")
    #expect(AppearanceSettings.height >= needed + 30 && AppearanceSettings.height <= needed + 70,
            "Appearance (\(AppearanceSettings.height)) for content ending at \(needed)")
  }
}
