import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// Memory, its own place in the sidebar (feature: memory.page), drawn offscreen against the demo server: the page draws
/// its words at a narrow and a wide detail column, light and dark (`SUSLIK_SNAPSHOTS=DIR swift test --filter
/// MemoryPageTests` writes them); the place sits among the sections with its badge; old and new links land on it.
@MainActor @Suite(.serialized) struct MemoryPageTests {
  /// The demo's store and sections with the Memory page's three answers in: Gmail importing, Telegram and WhatsApp
  /// offered, two graph sources behind.
  static func demo() async -> (Store, Sections) {
    let (store, sections) = await GraphPageTests.demo()
    await sections.graphs.checkAvailable()
    await sections.graphs.loadHealth()
    // As the window follows it, under the demo's account: a window another test opens (the same account) then keeps it
    // rather than starting it afresh.
    let feed = MemoryImportFeed.shared
    let follow = Task { await feed.follow(store.backend, account: store.session.token) }
    defer { follow.cancel() }
    // The demo's own answer, not one left by another suite's demo (another importing state) under the same account:
    // the feed is shared, and the windows of suites running meanwhile follow it under their own accounts and demos,
    // which empties or replaces what it holds at any moment. A follow reads once a minute, so the wait read nothing
    // again and ran out (run 49041624359): read the demo's answer again until it is in. Last, with nothing awaited
    // after it, so the caller gets the feed as it was read.
    func read() -> Bool { feed.status?.state == .importing && feed.connections != nil }
    await until("the import status and connections") {
      if read() { return true }
      await feed.refresh(store.backend)
      return read()
    }
    return (store, sections)
  }

  @Test func pagesDrawTheirWords() async throws {
    let (store, sections) = await Self.demo()
    // The demo's answers in a feed of this test's own: the shared one is the windows' of other suites too, which may
    // read their own demo into it at any await (run 49041624359: another state and another order here).
    let feed = MemoryImportFeed()
    await feed.refresh(store.backend)
    #expect(sections.memoryOverview(feed: feed).memoryImport?.state == .importing)
    // The server's order (the import's Gmail first), and Oura, a connector, as a source like the rest.
    #expect(sections.memoryOverview(feed: feed).sources.map(\.id) == ["gmail", "whatsapp", "telegram", "meetings", "cx-oura", "cx-my-weather"])
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [560, 900] as [CGFloat] {
        let page = MemoryPage(sections: sections).environment(sections)
        let rep = try #require(await Offscreen.draw(page, size: NSSize(width: width, height: 1400), look: look, settle: 1.2))
        if let dir { try Offscreen.write(rep, "\(dir)/memory-page-\(Int(width))-\(name).png") }
        // The three questions' card at the top, what needs him under it, the sources further down.
        #expect(Offscreen.ink(rep, in: CGRect(x: 24, y: 20, width: width - 48, height: 120)) > 0.01, "\(name) \(width): the top")
        #expect(Offscreen.ink(rep, in: CGRect(x: 24, y: 260, width: width - 48, height: 200)) > 0.01, "\(name) \(width): needs you")
        // (a wide dark row has little ink: its words are short against its width)
        #expect(Offscreen.ink(rep, in: CGRect(x: 24, y: 560, width: width - 48, height: 300)) > 0.005, "\(name) \(width): the sources")
        for part in [MemoryPart.details, .review("bad_date")] {
          sections.memoryPart = part
          let other = try #require(await Offscreen.draw(MemoryPage(sections: sections).environment(sections), size: NSSize(width: width, height: 1400), look: look, settle: 1.5))
          if let dir { try Offscreen.write(other, "\(dir)/memory-\(part.rawValue)-\(Int(width))-\(name).png") }
          #expect(Offscreen.ink(other, in: CGRect(x: 24, y: 20, width: width - 48, height: 200)) > 0.01, "\(name) \(width): \(part.rawValue)")
        }
        sections.memoryPart = nil
      }
      let list = try #require(await Offscreen.draw(MemoryList(sections: sections).environment(sections), size: NSSize(width: 300, height: 400), look: look, settle: 0.8))
      if let dir { try Offscreen.write(list, "\(dir)/memory-list-\(name).png") }
      #expect(Offscreen.ink(list, in: CGRect(x: 16, y: 10, width: 268, height: 150)) > 0.01, "\(name): the parts")
      let sidebar = FoldersView(store: sections.store, place: .constant(.section(.memory))).environment(sections)
      let side = try #require(await Offscreen.draw(sidebar, size: NSSize(width: 220, height: 640), look: look, settle: 1))
      if let dir { try Offscreen.write(side, "\(dir)/memory-sidebar-\(name).png") }
    }
  }

  /// Memory is a section of its own, after Graphs, always there; its badge is the page's count of things to look at,
  /// and the list's parts share it out.
  /// A window that closes before its follow of the feed ever runs (another test's, or a sign-in switched at once)
  /// leaves the feed as it was: a follow that never reads does not empty it. Otherwise the Memory page, which reads the
  /// feed once as it appears, showed nothing until something read it again (OfflinePlacesTests' "memory: shows
  /// nothing" while a window of another suite opened and closed).
  @Test func aFollowCancelledBeforeItRunsLeavesTheFeedAsItWas() async throws {
    let (store, _) = await GraphPageTests.demo()
    let feed = MemoryImportFeed()
    await feed.refresh(store.backend)
    #expect(feed.status != nil && feed.connections != nil && feed.freshness.hasData)
    let other = Task { await feed.follow(DemoBackend(wordDelay: 0), account: "another-account") }
    other.cancel()
    await other.value
    #expect(feed.status != nil && feed.connections != nil && feed.freshness.hasData, "the feed still shows what it read")
    // A follow that runs under another account starts that account afresh and reads it.
    let next = Task { await feed.follow(store.backend, account: "another-account") }
    await until("the other account's status") { feed.status != nil && feed.freshness.hasData }
    next.cancel()
    await next.value
  }

  @Test func theSidebarHasMemoryWithItsBadge() async throws {
    #expect(SectionPlace.allCases.map(\.rawValue) == ["inbox", "meetings", "people", "graphs", "memory", "notes", "map"])
    #expect(SectionPlace.memory.title == "Memory" && SectionPlace.memory.icon == "brain")
    let (store, sections) = await Self.demo()
    // A feed of this test's own: the windows other suites open meanwhile follow the shared one, each with its own demo
    // (where Telegram is not importing), and once read a badge of 0 here.
    let feed = MemoryImportFeed()
    await feed.refresh(store.backend)
    // The demo as it starts: Telegram not imported, its backup "off": not counted. WhatsApp's state is behind (its
    // phone's backup is old): one thing to look at, as its own sheet says (one source of truth).
    #expect(sections.memoryOverview(feed: feed).attention == [.stale(source: "whatsapp")])
    // Telegram importing: its two backups are behind.
    let demo = try #require(store.backend as? DemoBackend)
    await demo.showConnectHistory("telegram", "importing")
    await feed.refresh(store.backend)
    await sections.graphs.loadHealth(force: true)
    let o = sections.memoryOverview(feed: feed)
    #expect(o.badge == 2)
    // The list: the page, a part for each kind of problem to answer (its count), Details.
    let needs = MemoryHome.needs(o, setup: feed.sources, issues: sections.graphs.issues.value)
    let parts = MemoryList.parts(needs)
    #expect(parts == [.overview, .review("duplicate"), .review("junk_person"), .review("bad_date"), .details])
    #expect(parts.map { MemoryList.count($0, needs) } == [2, 2, 2, 2, 0])
  }

  /// suslik://memory, the page's parts, and Data Health's old place in Graphs all open Memory.
  @Test func linksLandOnMemory() async throws {
    let (_, sections) = await Self.demo()
    #expect(sections.show(try #require(DeepLink(string: "suslik://memory")).showTarget) == .memory)
    #expect(sections.show("memory:sources") == .memory && sections.memoryPart == .overview)
    #expect(sections.show("memory:details") == .memory && sections.memoryPart == .details)
    // feature: memory.cards
    #expect(sections.show(try #require(DeepLink(string: "suslik://memory/cards")).showTarget) == .memory && sections.memoryPart == .cards)
    #expect(sections.show("memory:review-bad_date") == .memory && sections.memoryPart == .review("bad_date"))
    #expect(sections.show("graphs:health") == .memory && sections.memoryPart == .overview)
    #expect(sections.show("graphs:pulse") == .graphs && sections.graphs.tab == .pulse)
    #expect(!GraphTab.allCases.map(\.rawValue).contains("health"), "Data Health is Memory's, not a second copy in Graphs")
  }

  // feature: memory.cards
  /// The list has a row for what Suslik knows once the server's cards are in, and none without; a subject and a card
  /// open from it stay under that row.
  @Test func theListHasARowForTheCards() async throws {
    let (_, sections) = await Self.demo()
    #expect(!MemoryList.parts([], cards: nil).contains(.cards) && !MemoryList.parts([], cards: MemoryCards(subjects: [])).contains(.cards))
    await sections.graphs.loadCards()
    let cards = try #require(sections.graphs.cards.value)
    #expect(MemoryList.parts([], cards: cards) == [.overview, .cards, .details])
    for p in [MemoryPart.cards, .subject("vehicles"), .card("demo-bike")] {
      #expect(p.row == .cards && MemoryPart(rawValue: p.rawValue) == p)
    }
  }

  /// The subjects, a subject's cards and a card draw their words at both widths, light and dark; a long card in Russian
  /// is drawn whole (its text is as high as its lines need).
  @Test func theCardsDrawTheirWords() async throws {
    let (_, sections) = await Self.demo()
    await sections.graphs.loadCards()
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [560, 900] as [CGFloat] {
        for part in [MemoryPart.overview, .cards, .subject("vehicles"), .card("demo-bike"), .card("demo-car"), .card("demo-tram")] {
          sections.memoryPart = part
          let rep = try #require(await Offscreen.draw(MemoryPage(sections: sections).environment(sections), size: NSSize(width: width, height: 1100), look: look, settle: 1))
          if let dir { try Offscreen.write(rep, "\(dir)/cards-\(part.rawValue)-\(Int(width))-\(name).png") }
          #expect(Offscreen.ink(rep, in: CGRect(x: 24, y: 20, width: width - 48, height: 200)) > 0.005, "\(name) \(width): \(part.rawValue)")
        }
      }
      sections.memoryPart = .card("demo-bike")
      let list = try #require(await Offscreen.draw(MemoryList(sections: sections).environment(sections), size: NSSize(width: 300, height: 400), look: look, settle: 0.8))
      if let dir { try Offscreen.write(list, "\(dir)/cards-list-\(name).png") }
      sections.memoryPart = nil
    }
  }

  /// A card opens at its top, however far down its subject he was; Back shows the subject where he left it.
  @Test func backFromACardIsWhereHeLeftTheSubject() async throws {
    let (_, sections) = await Self.demo()
    await sections.graphs.loadCards()
    sections.memoryPart = .subject("vehicles")
    _ = NSApplication.shared
    let size = NSSize(width: 560, height: 260)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: MemoryPage(sections: sections).environment(sections).frame(width: size.width, height: size.height))
    window.contentView = host
    func scroll(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(scroll).first }
    func offset() -> CGFloat? { host.layoutSubtreeIfNeeded(); return scroll(host)?.contentView.bounds.minY }
    await until("the subject") { (scroll(host)?.documentView?.frame.height ?? 0) > 400 }
    let top = try #require(offset())
    sections.memoryPart = .card("demo-tram")   // the last one, far below this window's height
    await until("the card, from its top") { (scroll(host)?.documentView?.frame.height ?? 999) < 400 && abs((offset() ?? 99) - top) < 2 }
    sections.memoryPart = .subject("vehicles")
    await until("the subject where he left it") { (offset() ?? 0) > top + 100 }
  }

  /// Your Cap…'s sheet (feature: memory.page) draws its words in both modes, light and dark: the choice, and the time
  /// left now and at the new cap.
  @Test func theCapSheetDrawsItsWords() async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    for (state, mode) in [(MemoryImport.Demo.pausedSubscription, "subscription"), (.importingAPIKey, "api-key")] {
      let demo = DemoBackend(wordDelay: 0)
      await demo.showMemoryImport(state)
      let cap = try #require(try await demo.memoryImportCap())
      let e = MemoryCapEditor(cap: cap) { a in try await demo.setMemoryImportCap(a) }
      if cap.mode == .subscription { e.pick(0.35) } else { e.text = "10" }
      #expect(e.seconds != nil && e.seconds != cap.seconds, "\(mode): the time left at the new cap")
      for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        let sheet = MemoryCapSheet(editor: e) {}.frame(maxHeight: .infinity, alignment: .top)
        let rep = try #require(await Offscreen.draw(sheet, size: NSSize(width: 460, height: 300), look: look, settle: 0.5))
        if let dir { try Offscreen.write(rep, "\(dir)/memory-cap-\(mode)-\(name).png") }
        #expect(Offscreen.ink(rep, in: CGRect(x: 20, y: 16, width: 200, height: 24)) > 0.02, "\(mode) \(name): its title")
        #expect(Offscreen.ink(rep, in: CGRect(x: 20, y: 50, width: 420, height: 160)) > 0.01, "\(mode) \(name): its choice and effect")
      }
    }
  }
}
