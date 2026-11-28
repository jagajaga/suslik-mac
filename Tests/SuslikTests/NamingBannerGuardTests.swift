import Foundation
import Testing

/// Naming progress (feature: meetings.voice_naming_progress) looks the same everywhere: every page that shows a voice
/// change uses NamingBanners / NamingRowStatus (NamingUI.swift), none builds its own strip; and its counted words have
/// plural forms ("in 1 meeting / 3 meetings").
@Suite struct NamingBannerGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func sources() throws -> [(name: String, text: String)] {
    let dir = root.appendingPathComponent("Sources/Suslik")
    let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
    return try files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
  }

  @Test func oneBannerForEveryPage() throws {
    let all = try Self.sources()
    // The words of a change's strip are put together in one place only.
    for (name, text) in all where name != "NamingUI.swift" {
      #expect(!text.contains("NamingText.title(") && !text.contains("NamingText.detail(") && !text.contains("NamingText.others("),
              "\(name) builds its own naming strip: use NamingBanners")
    }
    let pages = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0.text) })
    for page in ["MeetingsView.swift", "PeopleView.swift"] {
      #expect(pages[page]?.contains("NamingBanners(") == true, "\(page) shows no naming banner")
      #expect(pages[page]?.contains("NamingRowStatus(") == true, "\(page) shows no naming progress in its rows")
      #expect(pages[page]?.contains(".namingProgress(sections)") == true, "\(page) cannot open the progress sheet")
    }
  }

  @Test func plurals() throws {
    let url = Self.root.appendingPathComponent("Sources/Suslik/Resources/Localizable.xcstrings")
    let strings = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["strings"] as? [String: Any])
    func en(_ key: String, _ form: String) -> String? {
      let p = ((((strings[key] as? [String: Any])?["localizations"] as? [String: Any])?["en"] as? [String: Any])?["variations"] as? [String: Any])?["plural"]
      return (((p as? [String: Any])?[form] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
    }
    for key in ["Updated in %lld meetings", "Compared with %lld other voices", "%lld similar voices",
                "Also recognised %lld voices that were the same person", "Naming %lld voices"] {
      #expect(en(key, "one") != nil && en(key, "other") == key, "\(key) has no plural forms")
    }
    #expect(en("Updated in %lld meetings", "one") == "Updated in %lld meeting")
  }
}
