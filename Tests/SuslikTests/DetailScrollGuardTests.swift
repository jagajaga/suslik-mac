import Foundation
import Testing

/// A section's page that scrolls from the top of the detail column scrolls under the window's floating toolbar: it is
/// a DetailScroll, which fades what goes under the toolbar's band (Memory showed "Sources: Telegram, WhatsApp, a…"
/// beside the toolbar's pill). Every other scroll view in the sections says here why it never reaches that band, so a
/// new page cannot skip the fade by accident. feature: memory.page
@Suite struct DetailScrollGuardTests {
  /// The bare scroll views per file, each with why the toolbar's band is not over it.
  static let elsewhere: [String: (count: Int, why: String)] = [
    "GraphsView.swift": (2, "How You Know's words under the drawing, a floating panel's overflow"),
    "PeopleView.swift": (1, "Overview, under the person's header, tabs and divider"),
    "AsksView.swift": (1, "Settings ▸ Circles, in the Settings window (no toolbar over it); Asks and Circles in the detail are DetailScrolls"),
    "MeetingsView.swift": (2, "Summary and People, under the meeting's header, tabs and divider (the transcript is SuslikUI's)"),
    "AsksView.swift": (2, "Settings ▸ Circles and Settings ▸ Connected Susliks, in the Settings window: no floating toolbar over them"),
  ]

  static func sections() throws -> [(String, String)] {
    let dir = SelectionSummaryGuardTests.sources.appendingPathComponent("Sections")
    return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "swift" }
      .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
  }

  @Test func pagesUnderTheToolbarFadeIt() throws {
    let files = try Self.sections()
    #expect(files.count > 10, "the sections' files: \(files.map(\.0))")
    var found: [String: Int] = [:]
    for (name, src) in files {
      // `ScrollView {` or `ScrollView(…) {`, not DetailScroll's own.
      let bare = src.components(separatedBy: "\n").filter { l in
        (l.contains("ScrollView {") || l.contains("ScrollView(")) && !l.contains("ScrollViewReader") && !l.contains("struct DetailScroll")
          && !l.trimmingCharacters(in: .whitespaces).hasPrefix("//") && !l.trimmingCharacters(in: .whitespaces).hasPrefix("///")
      }
      let inComponent = name == "SectionsColumns.swift" ? 1 : 0   // DetailScroll's own ScrollView
      if bare.count > inComponent { found[name] = bare.count - inComponent }
    }
    #expect(found == Self.elsewhere.mapValues(\.count), """
      A scroll view in the sections that is not a DetailScroll. A page that scrolls from the top of the detail column \
      is a DetailScroll; anything else is listed in DetailScrollGuardTests.elsewhere with why the toolbar is not over it.
      found: \(found.sorted { $0.key < $1.key })
      """)
    // The pages that scroll under the toolbar are DetailScrolls.
    for (name, page) in [("MemoryView.swift", "MemoryPage"), ("GraphLists.swift", "PulsePage"), ("GraphThreads.swift", "GraphThreadsPage"),
                         ("InboxView.swift", "InboxDetail"), ("NotesView.swift", "NotePage"),
                         ("AsksView.swift", "AsksDetail")] {
      let src = try #require(files.first { $0.0 == name }?.1, "\(name)")
      #expect(src.contains("struct \(page)") && (src.contains("DetailScroll {") || src.contains("DetailScroll(pinnedHeader: true) {")), "\(page) in \(name) is a DetailScroll")
    }
  }
}
