import Foundation
import Testing
@testable import SuslikUI
@testable import SuslikKit

/// The sidebar's badge on Memory and the page's "Needs You" rows are one rule (MemoryOverview.needsYou). Owner, Android
/// 2.1.117: a red badge on Memory and nothing on the page to explain it (the import paused by the week's share, three
/// sources behind only because of it). The same rule holds here, Mac and iPhone.
// feature: memory.page
@Suite struct MemoryBadgeRuleTests {
  static func setup(_ feeds: [(String, SourceState.Feed)]) -> MemorySourceList {
    // WhatsApp's last backup did part of its work: a phone's backup still uploading
    let partial = MemorySource.Backup(lastRun: .init(at: Date(timeIntervalSince1970: 1_796_630_000), ok: true,
                                                     message: "Imported 2 of 3 phones; +0303's backup is still uploading from the phone."))
    return MemorySourceList(sources: feeds.map { id, feed in
      MemorySource(id: id, label: id.capitalized, episodes: 10, backup: id == "whatsapp" ? partial : nil,
                   state: SourceState(on: true, feed: feed, count: 10, unit: "item"))
    })
  }

  static func overview(_ state: MemoryImport.State, _ setup: MemorySourceList) -> MemoryOverview {
    MemoryOverview(memoryImport: MemoryImport(state: state, sources: [.init(id: "telegram", total: 10, done: 2)], total: 10, done: 2),
                   connections: nil, health: nil, setup: setup)
  }

  /// The page's source rows (the review kinds are a different colour and never the badge's).
  static func rows(_ o: MemoryOverview, _ setup: MemorySourceList) -> [String] {
    MemoryHome.needs(o, setup: setup, issues: nil).filter { $0.kind == "source" }.compactMap(\.source)
  }

  @Test func theBadgeCountsExactlyThePagesRows() {
    let feeds: [SourceState.Feed] = [.current, .behind, .failed, .running, .off]
    var on = 0, off = 0
    for state in [MemoryImport.State.waiting, .importing, .paused, .stalled, .done] {
      for t in feeds { for w in feeds {
        let s = Self.setup([("telegram", t), ("whatsapp", w), ("gmail", .current)])
        let o = Self.overview(state, s)
        let rows = Self.rows(o, s)
        #expect(o.badge == rows.count, "\(state) telegram=\(t) whatsapp=\(w)")
        #expect(o.needsYou.map(Self.source) == rows, "\(state) telegram=\(t) whatsapp=\(w)")
        if rows.isEmpty { off += 1 } else { on += 1 }
      } }
    }
    #expect(on > 0 && off > 0)
  }

  static func source(_ a: MemoryOverview.Attention) -> String {
    switch a {
    case .missingKey(let s, _), .signIn(let s), .stale(let s): s
    case .paused: "paused"
    case .stalled: "stalled"
    }
  }

  @Test func aPauseForTheWeeksShareIsNoBadge() {
    let behind = Self.setup([("telegram", .behind), ("whatsapp", .behind), ("garmin", .behind)])
    for state in [MemoryImport.State.paused, .stalled] {
      let o = Self.overview(state, behind)
      #expect(o.badge == 0 && Self.rows(o, behind).isEmpty, "\(state)")
    }
    // a failed source is his to look at, paused or not
    let failed = Self.setup([("telegram", .behind), ("whatsapp", .failed)])
    #expect(Self.rows(Self.overview(.paused, failed), failed) == ["whatsapp"])
    #expect(Self.overview(.paused, failed).badge == 1)
    // the same sources behind while the import runs: rows, and the badge
    #expect(Self.rows(Self.overview(.importing, behind), behind) == ["telegram", "whatsapp", "garmin"])
    #expect(Self.overview(.importing, behind).badge == 3)
  }

  @Test func aPhoneBackupStillUploadingIsNoBadge() {
    let s = Self.setup([("telegram", .current), ("whatsapp", .current)])
    for state in [MemoryImport.State.waiting, .importing, .paused, .stalled, .done] {
      #expect(Self.overview(state, s).badge == 0 && Self.rows(Self.overview(state, s), s).isEmpty, "\(state)")
    }
  }

  /// No copy of the rule: the page iterates `needsYou` and never reads the import's state itself; the badge is its count;
  /// the sidebar, the window's title and the iPhone's tab read the badge.
  @Test func theBadgeAndThePageReadOneRule() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func read(_ p: String) throws -> String { try String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }
    let home = try read("Sources/SuslikUI/MemoryHome.swift")
    let start = try #require(home.range(of: "public static func needs(_ o: MemoryOverview"))
    let rest = home[start.lowerBound...]
    let body = String(rest[..<(rest.range(of: "\n  }\n")?.lowerBound ?? rest.endIndex)])
    #expect(body.contains("for a in o.needsYou"))
    #expect(!body.contains("o.attention") && !body.contains("memoryImport"))
    let overview = try read("Sources/SuslikKit/MemoryOverview.swift")
    #expect(overview.contains("public var badge: Int { needsYou.count }"))
    for p in ["Sources/Suslik/Sections/SectionsColumns.swift", "Sources/Suslik/RootView.swift", "iOS/App/PhoneRoot.swift"] {
      let src = try read(p)
      #expect(src.contains("memoryOverview.badge") || src.contains("setup: feed.sources).badge"), "\(p)")
      #expect(!src.contains("memoryOverview.attention") && !src.contains(".attention.count"), "\(p)")
    }
  }
}
