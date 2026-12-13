import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

// feature: offline.cache
/// One freshness indicator and one way to say a page could not load, for every place: a place that says "Updating…",
/// "Offline · updated …", "Couldn't update", "You're offline…" or "The server didn't answer…" its own way, draws its
/// own offline symbol, or is missing from RootView's list of what each place shows, fails here.
@MainActor @Suite struct FreshnessGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// The only files that may say these things: the model (its words), the gateway (the time limit's), the indicator.
  static let owners: Set<String> = ["Sources/SuslikKit/Offline/Freshness.swift", "Sources/SuslikKit/Gateway.swift", "Sources/SuslikUI/FreshnessIndicator.swift"]
  /// Settings ▸ Connections and the setup step keep #22's own offline note (ConnectOfflineNote, with its own kept copy,
  /// ConnectCache), and a Memory source's sheet its own line (with its own kept copy, MemorySourceCache), until they
  /// move onto ResponseCache and this indicator; no other file may join them.
  static let notYet: Set<String> = ["Sources/SuslikUI/ConnectionsSetup.swift", "Sources/SuslikUI/ConnectionsSettings.swift",
                                    "Sources/SuslikUI/MemorySourceSheet.swift"]
  static let words = ["Updating…", "Couldn't update", "Offline ·", "updated just now", "You're offline", "didn't answer in", "\"wifi.slash\"",
                      "Can't reach the server", "Nothing kept"]

  static func sources() -> [URL] {
    ["Sources/Suslik", "Sources/SuslikKit", "Sources/SuslikUI"].flatMap { dir in
      (FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { $0.pathExtension == "swift" }
    }
  }

  @Test func onlyTheOneIndicatorSaysHowFreshAPlaceIs() throws {
    var found: [String] = []
    let files = Self.sources()
    #expect(files.count > 100, "the scan found only \(files.count) files")
    for f in files {
      let rel = String(f.path.dropFirst(Self.root.path.count + 1))
      guard !Self.owners.contains(rel), !Self.notYet.contains(rel) else { continue }
      for (n, line) in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        for w in Self.words where code.contains(w) { found.append("\(rel):\(n + 1): \(w)") }
      }
    }
    #expect(found.isEmpty, "Say it with FreshnessIndicator / LoadProblemView / Freshness.text:\n\(found.joined(separator: "\n"))")
  }

  @Test func everyPlaceHasItsFreshness() {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    let sections = Sections(store: store)
    let files = FilesModel(backend: store.backend)
    let places: [Place] = [.all, .folder(1), .favourites, .files, .suggestions, .archive] + SectionPlace.allCases.map { .section($0) }
    for p in places { #expect(!RootView.freshness(for: p, store: store, sections: sections, files: files).isEmpty, "\(p) has no indicator") }
    // A page open beside its list counts too.
    sections.meetingSelection = ["rec_kickoff"]; sections.personSelection = "v_marcus"; sections.noteTarget = .vault("a.md")
    #expect(sections.freshness(for: .meetings).contains { $0 === sections.recordingFresh })
    #expect(sections.freshness(for: .people).contains { $0 === sections.personFresh })
    #expect(sections.freshness(for: .notes).contains { $0 === sections.noteFresh })
  }

  /// Each place loads through its freshness (what was kept first, then the server), and the window shows it.
  @Test func everyPlaceLoadsThroughItsFreshness() throws {
    let uses: [(String, String)] = [
      ("Sources/SuslikKit/Sections/InboxModel.swift", "fresh.load("), ("Sources/Suslik/Sections/SectionsModel.swift", "meetingsFresh.load("),
      ("Sources/Suslik/Sections/SectionsModel.swift", "peopleFresh.load("), ("Sources/Suslik/Sections/MeetingsView.swift", "fresh.load("),
      ("Sources/Suslik/Sections/PeopleView.swift", "fresh.load("), ("Sources/Suslik/Sections/NotesView.swift", "notesFresh.load("),
      ("Sources/Suslik/Sections/NotesView.swift", "fresh.load("), ("Sources/Suslik/Sections/GraphsModel.swift", "freshness.began()"),
      ("Sources/SuslikUI/MemoryImportView.swift", "freshness.began()"), ("Sources/SuslikKit/Store.swift", "freshness.load("),
      ("Sources/SuslikKit/Store.swift", "chatsFreshness.refresh"),
      ("Sources/Suslik/RootView.swift", ".freshness(onScreen"),
    ]
    for (file, use) in uses {
      let text = try String(contentsOf: Self.root.appendingPathComponent(file), encoding: .utf8)
      #expect(text.contains(use), "\(file) no longer uses \(use)")
    }
  }

  /// Every Retry and Try Again does something: a Settings page that loads from the server ends in the contract's words
  /// with Try Again (never "Loading…" for good), and a freshness that is not loaded through `load` (whose last load is
  /// its retry) is told what its retry is.
  @Test func everyRetryDoesSomething() throws {
    // The Mac's Settings window and the pages both apps share (SuslikUI's SettingsSections, ReadAloudSettings).
    let settings = try ["Sources/Suslik/SettingsView.swift", "Sources/SuslikUI/SettingsSections.swift", "Sources/SuslikUI/ReadAloudSettings.swift"]
      .map { try String(contentsOf: Self.root.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
    let states = settings.components(separatedBy: "LoadState(loading:").count - 1
    let retried = try Regex(#"LoadState\(loading:[^\n]*\) \{ await load\(\) \}"#)
    #expect(states >= 3, "the Settings pages' load states were not found")
    #expect(settings.matches(of: retried).count == states, "a Settings page's load state has no Try Again")
    for file in ["Sources/Suslik/Sections/GraphsModel.swift", "Sources/SuslikUI/MemoryImportView.swift", "Sources/SuslikKit/Store.swift"] {
      let text = try String(contentsOf: Self.root.appendingPathComponent(file), encoding: .utf8)
      let own = text.components(separatedBy: "freshness.began()").count - 1 + text.components(separatedBy: "Freshness.refresh {").count - 1
      let told = text.components(separatedBy: ".onRetry {").count - 1
      #expect(own == 0 || told >= min(own, 2), "\(file): a freshness loaded its own way has no retry (\(own) loads, \(told) retries)")
    }
  }
}
