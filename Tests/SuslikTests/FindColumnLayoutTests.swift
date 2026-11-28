import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The toolbar field's results in the middle column, laid out in an offscreen window as wide as the owner's windows
/// (567, 900, 1400, 2057) with the column at each width it can have there (240 its least, 300 as it opens, 400 dragged
/// to its most, where it fits): every row inside the column, and every part of a row (picture, title, date, who, the "why" hint, the
/// words that matched, a meeting's moment) inside its row, none on another, none squeezed away. feature: search.universal
@MainActor @Suite(.serialized) struct FindColumnLayoutTests {
  struct Harness: View {
    let model: SearchPaletteModel
    let store: Store
    let column: CGFloat
    @FocusState private var field: Bool
    var body: some View {
      HStack(spacing: 0) {
        Color.gray.opacity(0.08).frame(width: 200)
        FindColumn(model: model, store: store, fieldFocused: $field).frame(width: column)
        Divider()
        Color.clear
      }
    }
  }

  static func store() async -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.refresh()
    return s
  }

  static func model(_ store: Store, _ query: String, scope: Set<Int64> = []) async -> SearchPaletteModel {
    let m = SearchPaletteModel(backend: store.backend, history: nil, presentation: .list)
    m.debounce = 0
    m.localChats = { q in LocalChatFind.items(store.chats + store.archived, query: q) }
    m.scope = scope
    m.query = query
    await m.settle()
    // The second result picked (the selection's look is part of the row).
    if let second = m.rows.filter(\.selectable).dropFirst().first { m.pick(second.id) }
    return m
  }

  static let queries = ["sample", "fundation", "type:meeting from:jan", "semester", "vexley"]

  @Test(arguments: [567, 900, 1400, 2057] as [CGFloat])
  func everyRowFitsTheColumn(_ window: CGFloat) async throws {
    let store = await Self.store()
    for query in Self.queries {
      let model = await Self.model(store, query)
      let refs = model.rows.compactMap(\.item?.ref)
      #expect(!refs.isEmpty, "\(query)")
      // The widths the column can have beside the folders (200) with some of the detail column left.
      for column in [240, 300, 400] as [CGFloat] where 200 + column <= window - 60 {
        let probe = FindLayoutProbe()
        let height: CGFloat = 2600
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: window, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Harness(model: model, store: store, column: column)
          .frame(width: window, height: height)
          .environment(\.findLayoutProbe, probe)
          .environment(\.backend, store.backend))
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        await until("every row laid out, \(query) in a \(Int(window)) window, column \(Int(column))") { !refs.contains(where: { probe.frames[$0]?["row"] == nil }) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let at = "\(query) in a \(Int(window)) window, column \(Int(column))"
        let col = try #require(probe.frames["column"]?["column"], "\(at): no column")
        #expect(abs(col.width - column) < 0.5 && abs(col.minX - 200) < 0.5, "\(at): the column is \(col)")
        if let chips = probe.frames["column"]?["chips"] { #expect(chips.minX >= col.minX - 0.5 && chips.maxX <= col.maxX + 0.5, "\(at): chips \(chips)") }
        var previous: CGRect?
        for ref in refs {
          guard let parts = probe.frames[ref], let row = parts["row"] else { Issue.record("\(at): \(ref) was not laid out"); continue }
          let r = "\(at), \(ref)"
          // The row in the column, under the one before it.
          #expect(row.minX >= col.minX - 0.5 && row.maxX <= col.maxX + 0.5, "\(r): row \(row) outside the column \(col)")
          if let previous { #expect(row.minY >= previous.maxY - 0.5, "\(r): row \(row) on the one above \(previous)") }
          previous = row
          // Each part whole inside its row, 8 pt clear of the row's sides (its padding: the selection's rounded corners).
          for (name, f) in parts where name != "row" {
            #expect(f.minX >= row.minX + 8 && f.maxX <= row.maxX - 8 && f.minY >= row.minY - 0.5 && f.maxY <= row.maxY + 0.5,
                    "\(r): \(name) \(f) is not inside its row \(row)")
          }
          // The title has room, and the date beside it is whole and not on it.
          let title = try #require(parts["title"], "\(r): no title")
          #expect(title.width >= 60, "\(r): the title is squeezed to \(title.width)")
          if let date = parts["date"] {
            #expect(date.width >= 12 && date.minX >= title.maxX + 3.5, "\(r): date \(date), title \(title)")
          }
          // The hint beside who or where, or under it.
          if let hint = parts["hint"], let who = parts["subtitle"] {
            #expect(hint.minX >= who.maxX + 5.5 || hint.minY >= who.maxY - 0.5, "\(r): hint \(hint) on \(who)")
          }
          if let snippet = parts["snippet"] { #expect(snippet.height >= 12 && snippet.minY >= title.maxY - 0.5, "\(r): snippet \(snippet)") }
        }
        w.close()
      }
    }
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter findColumnSnapshots`: the column drawn offscreen (AppKit's own drawing,
  /// no glass), light and dark, at its three widths, to look at without a screen session.
  @Test func findColumnSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let store = await Self.store()
    for (query, name, scope) in [("sample", "results", []), ("fundation", "typo", []), ("type:meeting from:jan", "chips", []), ("semester", "moment", []),
                                 ("sample", "folder", [101, 104])] as [(String, String, Set<Int64>)] {
      let model = await Self.model(store, query, scope: scope)
      for (look, tag) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        for column in [240, 300, 400] as [CGFloat] {
          let view = Harness(model: model, store: store, column: column).environment(\.backend, store.backend)
          try Offscreen.write(await Offscreen.draw(view, size: NSSize(width: 200 + column + 40, height: 900), look: look, settle: 1),
                              "\(dir)/find-\(name)-\(Int(column))-\(tag).png")
        }
      }
    }
    // The detail column's card for a file and a folder (the other kinds are their own pages: PageSnapshotTests).
    let sections = Sections(store: store)
    for (query, prefix, name) in [("has:file", "file:", "file"), ("folder 2", "folder:", "folder")] {
      let model = await Self.model(store, query)
      guard let item = model.rows.compactMap(\.item).first(where: { $0.ref.hasPrefix(prefix) }) else { Issue.record("no \(prefix) for \(query)"); continue }
      for (look, tag) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        let view = FindPreview(item: item, store: store, model: model, inspector: .constant(nil)).environment(sections).environment(\.backend, store.backend)
        try Offscreen.write(await Offscreen.draw(view, size: NSSize(width: 520, height: 420), look: look), "\(dir)/find-card-\(name)-\(tag).png")
      }
    }
  }
}
