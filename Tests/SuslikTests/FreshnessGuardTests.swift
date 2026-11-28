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
  /// ConnectCache) until they move onto ResponseCache and this indicator; no other file may join them.
  static let notYet: Set<String> = ["Sources/SuslikUI/ConnectionsSetup.swift", "Sources/SuslikUI/ConnectionsSettings.swift"]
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
      ("Sources/Suslik/Sections/SectionsModel.swift", "inboxFresh.load("), ("Sources/Suslik/Sections/SectionsModel.swift", "meetingsFresh.load("),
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
}
