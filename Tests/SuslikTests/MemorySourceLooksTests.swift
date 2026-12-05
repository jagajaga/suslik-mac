import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// Memory ▸ a source's setup sheet (feature: memory.sources), drawn whole for every source of the demo server, light and
/// dark, at its width and a narrow one: nothing is drawn past the sheet's margins (a line too wide for it would be cut
/// at its edge), each part that the source offers is drawn and none it does not; and the Memory page's Data health
/// cards, which open it, at a narrow and a wide detail column. `SUSLIK_SNAPSHOTS=DIR swift test --filter
/// MemorySourceLooksTests` writes the pictures.
@MainActor @Suite(.serialized) struct MemorySourceLooksTests {
  static let looks: [(NSAppearance.Name, String)] = [(.aqua, "light"), (.darkAqua, "dark")]

  /// The demo with something in each state: Telegram imported (8 days behind, Feed Now offered), WhatsApp's backup
  /// running, Gmail fed a moment ago, a stray namespace's removal queued.
  static func demo() async throws -> (DemoBackend, MemorySourceList) {
    let d = DemoBackend(wordDelay: 0)
    await d.showConnectHistory("telegram", "importing")
    await d.showSourceAction("whatsapp", "backup-now", "running")
    await d.showSourceAction("gmail", "feed-now", "done")
    await d.showSourceAction("other", "remove", "queued")
    return (d, try #require(try await d.memorySources()))
  }

  /// The sheet as tall as it wants at [width], drawn.
  static func draw(_ s: MemorySource, backend: SectionsBackend, width: CGFloat, look: NSAppearance.Name) async -> (NSBitmapImageRep?, CGFloat) {
    let sheet = MemorySourceSheet(editor: MemorySourceEditor(source: s, backend: backend), upload: { _ in }, maxHeight: .infinity, width: width, follows: false) {}
    let host = NSHostingView(rootView: sheet)
    host.frame = NSRect(x: 0, y: 0, width: width, height: 2400)
    host.layoutSubtreeIfNeeded()
    let height = ceil(host.fittingSize.height)
    return (await Offscreen.draw(sheet, size: NSSize(width: width, height: height), look: look, settle: 0.5), height)
  }

  @Test(arguments: [560, 440] as [CGFloat]) func everySheetDrawsWithinItsMargins(width: CGFloat) async throws {
    let (d, list) = try await Self.demo()
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for (look, name) in Self.looks {
      for s in list.sources {
        let (rep, height) = await Self.draw(s, backend: d, width: width, look: look)
        let r = try #require(rep, "\(s.id)")
        if let dir { try Offscreen.write(r, "\(dir)/memory-source-\(s.id)-\(Int(width))-\(name).png") }
        #expect(height > 120 && height < 2400, "\(s.id) \(width): \(height) tall")
        // The title and the state at the top.
        #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 18, width: width - 40, height: 50)) > 0.01, "\(s.id) \(width) \(name): the header")
        // Nothing painted in the 20-point margins: every line fits the sheet (its words wrap, its controls stay in).
        #expect(Offscreen.ink(r, in: CGRect(x: 0, y: 0, width: 16, height: height)) < 0.0005, "\(s.id) \(width) \(name): the left margin")
        #expect(Offscreen.ink(r, in: CGRect(x: width - 16, y: 0, width: 16, height: height)) < 0.0005, "\(s.id) \(width) \(name): the right margin")
      }
    }
  }

  /// Each sheet draws the parts its source offers, and no other (read from what the sheet's words are measured as).
  @Test func onlyThePartsItOffers() async throws {
    let (d, list) = try await Self.demo()
    func words(_ id: String) async throws -> Set<String> {
      let probe = ContrastProbe()
      let sheet = MemorySourceSheet(editor: MemorySourceEditor(source: try #require(list[id]), backend: d), maxHeight: .infinity, follows: false) {}
        .environment(\.contrastProbe, probe)
      let rep = try #require(await Offscreen.draw(sheet, size: NSSize(width: 560, height: 2000), settle: 0.4))
      // Every word measured is readable: WCAG's 4.5:1 against what is behind it.
      let picture = try #require(rep.cgImage)
      let k = CGFloat(rep.pixelsWide) / 560
      for (what, r) in probe.frames where r.width > 2 && r.height > 2 {
        let px = CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral
        let ratio = TextContrast.ratio(picture, px) ?? 0
        #expect(ratio >= 4.5, "\(id) \(what): \(ratio)")
      }
      return Set(probe.frames.keys)
    }
    let telegram = try await words("telegram")
    for w in ["source status", "source behind", "source feed", "source since", "source priority", "source backup", "scope groups rule", "source sign-in", "source remove"] {
      #expect(telegram.contains(w), "telegram: \(w)")
    }
    #expect(!telegram.contains("filter filter") && !telegram.contains("timeline help"))
    let gmail = try await words("gmail")
    #expect(gmail.contains("filter filter rule") && gmail.contains("filter dropped value") && !gmail.contains("source since"))
    #expect(gmail.contains("action feed-now"), "the last action's state")
    let whatsapp = try await words("whatsapp")
    #expect(whatsapp.contains("phone …0001 key") && whatsapp.contains("action backup-now") && whatsapp.contains("source behind"))
    let calendar = try await words("calendar")
    #expect(!calendar.contains("source feed") && !calendar.contains("source remove") && calendar.contains("source backup"))
    #expect(!calendar.contains("source span"), "a source read directly has no episodes to count")
    let location = try await words("location")
    #expect(location.contains("timeline help") && !location.contains("source sign-in"))
    let notes = try await words("notes")
    #expect(notes.contains("source feed") && notes.contains("source remove") && !notes.contains("source backup"))
    let other = try await words("other")
    #expect(other.contains("source namespace scratch") && other.contains("action remove") && !other.contains("source remove"))
    let slack = try await words("slack")
    #expect(slack.contains("source note") && !slack.contains("source backup") && !slack.contains("source remove"))
  }

  /// Offline: drawn from what this Mac kept, said to be from two hours ago; a priority changed and Feed Now asked for
  /// offline are marked as not sent; Remove is off, saying it needs the server.
  @Test func offlineSheetDraws() async throws {
    let (d, list) = try await Self.demo()
    let cache = MemorySourceCache(url: nil)
    cache.use(account: "looks")
    cache.show(list, savedAt: Date().addingTimeInterval(-2 * 3600), offline: true)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    cache.enqueue(try #require(MemorySourcePending(source: "gmail", action: .feedNow)))
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    for (look, name) in Self.looks {
      let probe = ContrastProbe()
      let sheet = MemorySourceSheet(editor: MemorySourceEditor(source: try #require(cache.list?["gmail"]), backend: d, cache: cache),
                                    maxHeight: .infinity, follows: false) {}.environment(\.contrastProbe, probe)
      let host = NSHostingView(rootView: sheet)
      host.frame = NSRect(x: 0, y: 0, width: 560, height: 2400)
      host.layoutSubtreeIfNeeded()
      let rep = try #require(await Offscreen.draw(sheet, size: NSSize(width: 560, height: ceil(host.fittingSize.height)), look: look, settle: 0.5))
      if let dir { try Offscreen.write(rep, "\(dir)/memory-source-gmail-offline-560-\(name).png") }
      #expect(probe.frames["source updated"] != nil && probe.frames["action feed-now"] != nil && probe.frames["source priority detail"] != nil)
    }
  }

  /// Data health and everything Суслик has, with the chevron on each card that opens a sheet, at a narrow and a wide
  /// detail column.
  @Test func healthCardsDraw() async throws {
    let (store, sections) = await MemoryPageTests.demo()
    let demo = try #require(store.backend as? DemoBackend)
    await demo.showConnectHistory("telegram", "importing")
    await sections.graphs.loadHealth(force: true)
    let setup = try #require(try await demo.memorySources())
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    for (look, name) in Self.looks {
      for width in [560, 900] as [CGFloat] {
        let page = ScrollView { DataHealthSection(sections: sections, setup: setup).padding(20) }.environment(sections)
        let rep = try #require(await Offscreen.draw(page, size: NSSize(width: width, height: 1500), look: look, settle: 1))
        if let dir { try Offscreen.write(rep, "\(dir)/memory-health-\(Int(width))-\(name).png") }
        #expect(Offscreen.ink(rep, in: CGRect(x: 20, y: 30, width: width - 40, height: 200)) > 0.01, "\(name) \(width): the cards")
      }
    }
    await demo.showConnectHistory("telegram", "off")
  }
}
