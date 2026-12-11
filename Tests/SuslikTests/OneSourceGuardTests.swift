import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// One source of truth for a source's memory (CONTRIBUTING.md "UI truth"): whether it is on, how much is in memory,
/// whether it is current and when it runs are read from its `state` (SourceState) on every screen. The old fields
/// (a source's `status`/`episodes`/`oldest`/`newest`/`memory.on`/`memory.schedule`, a connector's `memory.episodes/ready`,
/// data health's catalog `status`/`inGraph`, the pulse's own 3-day rule) are read only by the fallback for an older
/// server: `MemorySource.FeedState.fallback` in the model, and the few branches below that run only when there is no state.
@Suite struct OneSourceGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// The old fields, as screens would read them.
  static let old: [(name: String, pattern: String)] = [
    ("catalog inGraph", #"(?<!entry)\.inGraph\b"#),
    ("a catalog entry's status", #"\bentry\.(status|inGraph)\b"#),
    ("a graph source's status", #"\bsource\.status\b"#),
    ("a connector's memory copy", #"\b(m|memory)\.(episodes|ready)\b|memory\?\.on\b"#),
    ("a memory source's status", #"\b(set|setup|s|src)\??\.status\b"#),
    ("a source's count or days", #"\bs\.(episodes|oldest|newest)\b"#),
    ("a source's schedule text", #"\bm\.schedule\b"#),
    ("the pulse's own rule", #"\.lagging\(\)"#),
  ]

  /// (file, old field) -> why it may: each is a branch that runs only without a state.
  static let fallback: [String: [String: String]] = [
    "Sources/SuslikUI/MemoryParts.swift": [
      "a graph source's status": "SourceCard for a graph source the sources list does not have: data health's own word",
      "a connector's memory copy": "connectorBadge and the progress line for an older server, when the row has no state",
    ],
    "Sources/Suslik/Sections/MemoryHealth.swift": [
      "a catalog entry's status": "CatalogCard for an entry the sources list does not have (read directly)",
    ],
    "Sources/SuslikUI/HealthWords.swift": [
      "a source's count or days": "memoryBehind compares data health's graph source (GraphHealth.Source) newest, not a memory source's",
    ],
    "Sources/SuslikUI/ConnectionsMore.swift": [
      "a connector's memory copy": "ConnectorMemorySwitch.words and ConnectorMemoryText for an older server (no state)",
    ],
    "Sources/SuslikUI/ConnectionsExtension.swift": [
      "a connector's memory copy": "passes the extension's copy on to ConnectorMemorySwitch, which prefers the state",
    ],
  ]

  @Test func oldFieldsAreReadOnlyByTheFallback() throws {
    var found: [String] = []
    var files = 0
    for dir in ["Sources/Suslik", "Sources/SuslikUI", "iOS/App"] {
      let urls = FileManager.default.enumerator(at: Self.root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
      for f in urls {
        files += 1
        let rel = String(f.path.dropFirst(Self.root.path.count + 1))
        let text = try String(contentsOf: f, encoding: .utf8)
        // Only the files that show a memory source (the rest have their own `status`es: a chat's, a step's).
        guard text.contains("MemorySource") || text.contains("GraphHealth") || text.contains("MoreConnector.Memory")
                || text.contains("PulseAnswer") || text.contains("SourceState") else { continue }
        for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
          let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
          for o in Self.old where code.range(of: o.pattern, options: .regularExpression) != nil {
            if Self.fallback[rel]?[o.name] != nil { continue }
            // A GatewayError's status, a chat step's, a connection's: not a memory source's.
            if o.name == "a memory source's status", code.contains("e.status") || code.contains("GatewayError") { continue }
            found.append("\(rel):\(n + 1): \(o.name)")
          }
        }
      }
    }
    #expect(files > 100, "the scan found only \(files) files")
    #expect(found.isEmpty, "Read SourceState (MemorySource.state) instead:\n\(found.joined(separator: "\n"))")
  }

  /// The server's `state` is read as it is; without one, the fallback says the same as the old fields did, and a
  /// source switched off is off whatever its catalog said.
  @Test func theStateIsTheServersElseOneFallback() throws {
    let withState = try MemorySource.parse(Data(#"""
      {"id":"cx-garmin","label":"Garmin","status":"manual","episodes":0,"memory":{"on":true,"schedule":"every 30 minutes"},
       "state":{"on":true,"feed":"waiting","why":"Its first run has not finished.","count":0,"unit":"day",
                "schedule":{"every":1800},"nextRun":1796000000,"lastRun":null}}
      """#.utf8))
    #expect(withState.state.feed == .waiting && withState.state.schedule == .every(1800) && withState.state.unit == "day")
    #expect(HealthWords.feed(withState.state).text == "Not in memory yet")
    #expect(HealthWords.schedule(withState.state) == "Every 30 minutes")
    #expect(HealthWords.count(withState.state) == "Nothing in memory yet")

    let old = try MemorySource.parse(Data(#"""
      {"id":"telegram","label":"Telegram","status":"stale","episodes":120,"newest":"2026-11-20","memory":{"on":true,"schedule":"daily at 12:00"},
       "behind":{"reason":"not-fed","text":"12 days are backed up but not in memory yet."}}
      """#.utf8))
    #expect(old.state.feed == .behind && old.state.count == 120 && old.state.why == "12 days are backed up but not in memory yet.")
    #expect(old.state.needsLook)
    let off = try MemorySource.parse(Data(#"{"id":"gmail","label":"Gmail","status":"ok","episodes":5,"memory":{"on":false}}"#.utf8))
    #expect(off.state.feed == .off && !off.state.needsLook)
    let manual = try MemorySource.parse(Data(#"{"id":"assistant","label":"Suslik","status":"manual","episodes":5,"memory":{}}"#.utf8))
    #expect(manual.state.feed == .onSave && HealthWords.feed(manual.state).text == "Added as you chat · always up to date")
    let notes = try MemorySource.parse(Data(#"{"id":"notes","label":"Notes","status":"manual","episodes":5,"memory":{}}"#.utf8))
    #expect(notes.state.feed == .upload && HealthWords.feed(notes.state).text == "Imported once · not updated automatically")
  }

  /// A backup's schedule text from the server's zone loses its clock times until the structured one comes.
  @MainActor @Test func aBackupScheduleHasNoServerClockTime() {
    #expect(MemorySourceSheet.scheduled("daily at 12:00") == "Daily")
    #expect(MemorySourceSheet.scheduled("daily at 13:00, 17:00 and 21:00") == "Daily")
    #expect(MemorySourceSheet.scheduled("every 30 minutes") == "Every 30 minutes")
    #expect(MemorySourceSheet.scheduled("") == nil)
    // Its plan (newer servers) wins, in this device's zone.
    #expect(HealthWords.schedule(.every(6 * 3600)) == "Every 6 hours")
    for (u, w) in [("trip", "2 trips"), ("chat", "2 chats"), ("message", "2 messages"), ("contact", "2 contacts"), ("thread", "2 threads"), ("weird", "2 items")] {
      #expect(HealthWords.count(2, u) == w)
    }
  }

  /// A source's own row counts in its own noun: Garmin's days, Gmail's threads, never "conversation-days" for what is
  /// not a conversation.
  @MainActor @Test func aRowCountsInItsSourcesNoun() throws {
    let garmin = MoreConnector(id: "garmin", title: "Garmin", state: .connected, source: .catalog, on: true, memory: .init(on: true))
    var g = MemoryOverview.Source(id: "garmin", connection: nil, health: [])
    g.connector = garmin
    #expect(MemorySourceRow.unit(g) == "day")
    #expect(MemorySourceRow.unit(MemoryOverview.Source(id: "gmail", connection: nil, health: [])) == "thread")
    #expect(MemorySourceRow.unit(MemoryOverview.Source(id: "telegram", connection: nil, health: [])) == "conversation")
    var withState = MemoryOverview.Source(id: "gmail", connection: nil, health: [])
    withState.state = SourceState(on: true, feed: .current, count: 3, unit: "thread")
    #expect(MemorySourceRow.unit(withState) == "thread")
    #expect(MemorySourceRow.progressLine(.init(id: "garmin", total: 945, done: 945), unit: "day") == "\(HealthWords.count(945, "day")) in memory")
    #expect(MemorySourceRow.progressLine(.init(id: "gmail", total: 10, done: 2), unit: "thread") == "2 of \(HealthWords.count(10, "thread"))")
    let row = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/MemoryParts.swift"), encoding: .utf8)
    #expect(!row.contains("conversation-days"), "a source's row says its own noun")
  }

  /// "Up to date" never beside a history still being read in: "Importing · N of M …" instead; a source behind stays
  /// behind (Android's rule).
  @MainActor @Test func upToDateNeverWithMoreToRead() {
    let current = SourceState(on: true, feed: .current, count: 500, unit: "thread")
    let w = MemorySourceRow.words(current, reading: (500, 1_700))
    #expect(w.badge.text == "Importing" && w.count == "500 of \(HealthWords.count(1_700, "thread"))")
    #expect(MemorySourceRow.words(current, reading: nil).badge.text == "Up to date")
    let behind = SourceState(on: true, feed: .behind, count: 500, unit: "thread")
    #expect(MemorySourceRow.words(behind, reading: (500, 1_700)).badge.text != "Up to date")
  }

  /// With the import paused or stalled, the sources behind are said as one ("Paused · 4 sources behind", or the one
  /// named), and count once on the badge; three or more behind without a pause are counted, never listed; a failed run
  /// is named.
  @Test func aPausedImportSaysItsSourcesBehindAsOne() throws {
    let list = try MemorySourceList.parse(Data(#"""
      {"sources":[{"id":"telegram","label":"Telegram","state":{"on":true,"feed":"behind","count":10}},
                  {"id":"whatsapp","label":"WhatsApp","state":{"on":true,"feed":"behind","count":3}},
                  {"id":"gmail","label":"Gmail","state":{"on":true,"feed":"behind","count":4}},
                  {"id":"meetings","label":"Meetings","state":{"on":true,"feed":"behind","count":4}}]}
      """#.utf8))
    #expect(HealthWords.lookSummary(list.sources, importState: .paused) == "Paused · 4 sources behind")
    #expect(HealthWords.lookSummary(list.sources, importState: .stalled) == "Stalled · 4 sources behind")
    #expect(HealthWords.lookSummary(Array(list.sources.prefix(1)), importState: .paused) == "Paused · Telegram is behind")
    #expect(HealthWords.lookSummary(list.sources, importState: .importing) == "4 sources behind")
    #expect(HealthWords.lookSummary(Array(list.sources.prefix(2)), importState: nil).hasPrefix("Telegram: "))
    var failed = list
    failed.sources[2] = try MemorySource.parse(Data(#"{"id":"gmail","label":"Gmail","state":{"on":true,"feed":"failed","count":4}}"#.utf8))
    #expect(HealthWords.lookSummary(failed.sources, importState: .paused) == "Gmail: Failed")
    // The badge: one for the paused import, one for its sources behind (not four).
    let paused = MemoryImport(state: .paused, total: 10, done: 3)
    let o = MemoryOverview(memoryImport: paused, connections: nil, health: nil, setup: list)
    #expect(o.attention.filter { if case .stale = $0 { true } else { false } }.count == 1)
  }

  /// A source whose service is not connected reads "Not connected" (grey) on every surface, never "Up to date": they
  /// all say a source's word through HealthWords.badge, the one place that rule lives.
  @Test func notConnectedIsSaidEverywhere() throws {
    for f: SourceState.Feed in [.current, .waiting, .behind, .running] {
      let b = HealthWords.badge(SourceState(on: true, feed: f, count: 394, unit: "meeting"), reading: nil, unconnected: "Meeting notes")
      #expect(b.text == "Not connected" && b.tone == .off, "\(f)")
    }
    #expect(HealthWords.notConnected("Meeting notes", SourceState(on: true, feed: .current, count: 394, unit: "meeting"))
            == "Meeting notes not connected · \(HealthWords.count(394, "meeting")) in memory")
    // Every surface goes through badge: no screen words a source's feed on its own.
    var found: [String] = []
    for dir in ["Sources/Suslik", "Sources/SuslikUI", "iOS/App"] {
      let files = FileManager.default.enumerator(at: Self.root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "HealthWords.swift" } ?? []
      for f in files where try String(contentsOf: f, encoding: .utf8).contains("HealthWords.feed(") { found.append(f.lastPathComponent) }
    }
    #expect(found.isEmpty, "Say a source's word with HealthWords.badge: \(found)")
  }

  /// A paused source never offers "Pause": the cap's pause offers nothing (its line says until when), his own offers
  /// Resume.
  @MainActor @Test func aPausedSourceNeverOffersPause() {
    #expect(MemorySourceRow.button(on: true, capPaused: true, inMemory: true) == nil)
    #expect(MemorySourceRow.button(on: false, capPaused: false, inMemory: true) == .resume)
    #expect(MemorySourceRow.button(on: false, capPaused: true, inMemory: true) == .resume)
    #expect(MemorySourceRow.button(on: true, capPaused: false, inMemory: true) == .pause)
    #expect(MemorySourceRow.button(on: false, capPaused: false, inMemory: false) == .importIt)
  }

  /// The badge, the list's summary and the pulse count what the states say: a source behind but switched off is not one.
  @Test func theBadgeCountsTheStates() throws {
    let list = try MemorySourceList.parse(Data(#"""
      {"sources":[{"id":"telegram","label":"Telegram","state":{"on":true,"feed":"behind","count":10}},
                  {"id":"gmail","label":"Gmail","state":{"on":false,"feed":"behind","count":3}},
                  {"id":"whatsapp","label":"WhatsApp","state":{"on":true,"feed":"failed","count":0}},
                  {"id":"meetings","label":"Meetings","state":{"on":true,"feed":"current","count":4}}]}
      """#.utf8))
    let o = MemoryOverview(memoryImport: nil, connections: nil, health: nil, setup: list)
    #expect(Set(o.attention) == [.stale(source: "telegram"), .stale(source: "whatsapp")] && o.attention.count == 2)
  }

  // MARK: one name

  /// The memory sources by id: each has one name (HealthWords.name) on every surface that shows it.
  static let ids = "telegram|whatsapp|gmail|meetings|calendar|contacts|location|notes|garmin|slack|maps|other"
  /// A source's name written as its own literal ("case \"notes\": String(localized: \"Notes\")").
  static let ownName = #"case "("# + ids + #")"(, "[a-z]+")*: *(return )?(String\(localized: )?"[A-Z]"#
  /// A memory source's server label shown as it is, not through its one name.
  static let rawLabel = #"\b(s|source|src|setup|set|entry)\.label\b"#
  /// file -> why a literal there is not a source's name (HealthWords.swift is the one place).
  static let notAName: [String: String] = [
    "Sources/SuslikUI/HealthWords.swift": "the one place: name(), and source()'s own parts of the graph (WhatsApp chats, Telegram groups)",
    "Sources/SuslikUI/GraphText.swift": "a place's kind and the meetings view's legend (\"meetings\"), not the source",
  ]

  static func memorySurfaces() -> [URL] {
    let fm = FileManager.default
    var out: [URL] = []
    for dir in ["Sources/Suslik/Sections", "Sources/SuslikUI", "iOS/App", "Sources/SuslikKit"] {
      let urls = fm.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
      out += urls.filter { u in
        let n = u.lastPathComponent
        return n.hasSuffix(".swift") && (n.hasPrefix("Memory") || ["HealthWords.swift", "GraphText.swift", "MemoryParts.swift"].contains(n))
      }
    }
    return out
  }

  /// No memory surface names a source itself or shows its server label as it is: Data health said "Notes" where its
  /// sheet said "Notes and diary" (5 Dec 2026).
  @Test func eachSourceHasOneName() throws {
    var found: [String] = []
    let files = Self.memorySurfaces()
    for f in files {
      let rel = String(f.path.dropFirst(Self.root.path.count + 1))
      for (n, line) in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if Self.notAName[rel] == nil, code.range(of: Self.ownName, options: .regularExpression) != nil { found.append("\(rel):\(n + 1): names a source") }
        if rel != "Sources/SuslikUI/HealthWords.swift", code.range(of: Self.rawLabel, options: .regularExpression) != nil,
           !code.contains("HealthWords.") { found.append("\(rel):\(n + 1): shows a source's label as it is") }
      }
    }
    #expect(files.count > 8, "the scan found only \(files.count) files")
    #expect(found.isEmpty, "Call HealthWords.name (a source's one name):\n\(found.joined(separator: "\n"))")
  }

  /// And every surface says the same name: the sheet, Data health's part, the catalog card and the import.
  @Test func theSurfacesSayOneName() async throws {
    let all = try #require(try await DemoBackend(wordDelay: 0).memorySources())
    for id in ["telegram", "gmail", "meetings", "calendar", "contacts", "location", "notes", "slack", "other"] {
      let s = try #require(all[id], "\(id)")
      #expect(HealthWords.name(s) == HealthWords.name(id, label: "the server's own label"), "\(id)")
    }
    for id in ["meetings", "location", "notes", "other", "gmail"] { #expect(HealthWords.source(id) == HealthWords.name(id), "\(id)") }
    for id in ["telegram", "whatsapp", "gmail", "meetings"] { #expect(MemoryImportText.name(id) == HealthWords.name(id), "\(id)") }
    #expect(MemoryImportText.name("maps") == HealthWords.name("location"))
    #expect(HealthWords.source("notes") == "Notes and diary")
  }

  @Test func theNameScanSeesWhatItBans() {
    #expect(#"case "notes": String(localized: "Notes")"#.range(of: Self.ownName, options: .regularExpression) != nil)
    #expect(#"Text(entry.label)"#.range(of: Self.rawLabel, options: .regularExpression) != nil)
    #expect(#"case "notes": "note""#.range(of: Self.ownName, options: .regularExpression) == nil)
  }
}
