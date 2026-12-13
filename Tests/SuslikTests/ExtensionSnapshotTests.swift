// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// Every extension's row (ExtensionRow, as "Add a Service" lists them) and sheet (ExtensionSheet) drawn offscreen
/// against the demo server, one demo extension per sign-in kind (`demoEveryKind`) and the owner-client variant: each at
/// rest, each sign-in under way (a device link's QR code and then what it asks, the browser's and the guided setup's
/// waits), a token signed in, the setup checks, and, with the unbuilt kinds left unbuilt, each block's "not available
/// yet". At 640 and 900 wide, light and dark (`SUSLIK_SNAPSHOTS=DIR swift test --filter ExtensionSnapshotTests`).
/// Without the variable it still draws them and checks that their words are drawn. feature: connect.extensions
@MainActor @Suite struct ExtensionSnapshotTests {
  static let widths: [CGFloat] = [640, 900]
  /// The sheet's own width on the Mac, then the two page widths.
  static let sheetWidths: [CGFloat] = [ExtensionSheet.width, 640, 900]
  /// The smallest Settings window (SettingsView's minimum).
  static let smallest = NSSize(width: 640, height: 560)

  /// A device link under way with every section the sheet has: its code, accounts, what it keeps, runs, memory, backup,
  /// settings, reads and a link (as tall as a sheet gets).
  static func tall() async throws -> ExtensionSheetModel {
    let m = await model(allBuilt: true)
    let s = ExtensionSheetModel(id: id(.deviceLink), connections: m, demo: true)
    await s.signIn(try #require(s.current?.ways.first)) { _ in }
    var e = try #require(s.current)
    e.reads = "Reads your chats; sends nothing."
    e.link = Extension.Link(title: "Open the service's page", url: URL(string: "https://example.com/setup"))
    e.accounts = [.init(label: "home", name: "Ann Example")]
    e.stores += [.init(what: "Your chat history", sealed: false)]
    e.backup = .init(on: true, schedule: "daily", last: .init(at: Date().timeIntervalSince1970 - 3600, ok: true), destinations: ["disk"])
    e.settings = [.init(key: "EXAMPLE_SETTING", label: "Your user id", type: .digits, value: "12345"),
                  .init(key: "EXAMPLE_SWITCH", label: "Skip archived chats", type: .switch, value: "true")]
    e.actions += [Extension.Action.off]
    let i = try #require(m.list?.extensions?.extensions.firstIndex { $0.id == e.id })
    m.list?.extensions?.extensions[i] = e
    return s
  }

  static func model(allBuilt: Bool) async -> ConnectionsModel {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoEveryKind(true)
    await demo.demoAllBuilt(allBuilt)
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    return m
  }

  static func id(_ k: SignIn.Kind) -> String { "demo-" + k.rawValue }
  static let owner = "demo-oauth2-owner"
  static let shown = "demo-calendar-copy"

  /// The rows as the catalog's Services draws them, in a grouped form.
  static func rows(_ m: ConnectionsModel) -> some View {
    Form {
      Section {
        ForEach(m.services ?? []) { e in ExtensionRow(ext: e, model: m, open: {}) }
      } header: {
        Text("Services")
      }
    }
    .formStyle(.grouped)
  }

  static func sheet(_ s: ExtensionSheetModel, width: CGFloat) -> some View {
    ExtensionSheet(sheet: s, width: width, close: {}).frame(maxHeight: .infinity, alignment: .top)
  }

  /// Each picture's sheet, its calls already made: (file name, sheet).
  static func scenes() async throws -> [(String, ExtensionSheetModel)] {
    let m = await model(allBuilt: true)
    func sheet(_ id: String) -> ExtensionSheetModel { ExtensionSheetModel(id: id, connections: m, demo: true) }
    var out: [(String, ExtensionSheetModel)] = []
    for k in SignIn.Kind.known { out.append(("ext-\(k.rawValue)", sheet(id(k)))) }
    out.append(("ext-oauth2-owner", sheet(owner)))
    // A row the server shows before it moves: read-only, its state's word and the server's whole text.
    out.append(("ext-shown", sheet(shown)))
    // Under way, and done: each on a page of its own (the pictures at rest stay at rest).
    func fresh(_ id: String) async -> ExtensionSheetModel { ExtensionSheetModel(id: id, connections: await model(allBuilt: true), demo: true) }
    let qr = await fresh(id(.deviceLink))
    await qr.signIn(try #require(qr.current?.ways.first)) { _ in }
    out.append(("ext-device-link-qr", qr))
    let browser = await fresh(id(.oauth2))
    await browser.signIn(try #require(browser.current?.ways.first)) { _ in }
    out.append(("ext-oauth2-waiting", browser))
    let checks = await fresh(owner)
    await checks.setupCheck("client")
    out.append(("ext-oauth2-owner-checked", checks))
    // A check that fails says why, under it (the demo fails the redirect addresses' check).
    let failing = await model(allBuilt: true)
    await (failing.backend as? DemoBackend)?.demoFailingChecks(["redirects"])
    let failed = ExtensionSheetModel(id: owner, connections: failing, demo: true)
    await failed.setupCheck("client")
    await failed.setupCheck("redirects")
    out.append(("ext-oauth2-owner-check-failed", failed))
    let token = await fresh(id(.token))
    await token.signIn(try #require(token.current?.ways.first), values: ["token": "DemoToken-" + String(repeating: "x", count: 16)]) { _ in }
    out.append(("ext-token-connected", token))
    // A device link's code scanned: it asks for the two-step password (the demo takes its step on the clock).
    let input = ExtensionSheetModel(id: id(.deviceLink), connections: await model(allBuilt: true), demo: true)
    await input.signIn(try #require(input.current?.ways.first)) { _ in }
    try await Task.sleep(nanoseconds: UInt64((DemoExtensions.step + 0.3) * 1_000_000_000))
    await input.refresh()
    out.append(("ext-device-link-input", input))
    // Not built on this server: each block says so, the sheet stays.
    let unbuilt = await model(allBuilt: false)
    for (name, id) in [("device-link", id(.deviceLink)), ("embedded-web", id(.embeddedWeb)), ("oauth2-owner", owner)] {
      let s = ExtensionSheetModel(id: id, connections: unbuilt, demo: true)
      let way = try #require(s.current?.ways.first)
      if way.ownerClient { await s.setupCheck("client") } else { await s.signIn(way) { _ in } }
      out.append(("ext-\(name)-not-built", s))
    }
    return out
  }

  @Test func everyKindDrawsItsRowAndSheet() async throws {
    let scenes = try await Self.scenes()
    #expect(scenes[scenes.firstIndex { $0.0 == "ext-device-link-qr" }!].1.current?.login?.qr != nil)
    #expect(scenes.first { $0.0 == "ext-device-link-input" }?.1.current?.login?.input != nil)
    let failed = try #require(scenes.first { $0.0 == "ext-oauth2-owner-check-failed" }?.1)
    #expect(failed.checked == ["client": true, "redirects": false] && failed.checkWhy["redirects"]?.contains("redirect addresses") == true)
    #expect(scenes.filter { $0.0.hasSuffix("-not-built") }.allSatisfy { $0.1.notBuilt.count == 1 && $0.1.failure == nil })
    for (name, s) in scenes {
      let size = NSSize(width: ExtensionSheet.width, height: 900)
      let r = try #require(await Offscreen.draw(Self.sheet(s, width: size.width), size: size, settle: 0.4))
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "\(name): its title")
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 50, width: size.width - 40, height: 200)) > 0.01, "\(name): its words")
    }
    let m = await Self.model(allBuilt: true)
    #expect((m.services ?? []).count >= SignIn.Kind.known.count, "the catalogue's and the demo's extensions are rows")
    let rows = try #require(await Offscreen.draw(Self.rows(m), size: NSSize(width: 640, height: 1600), settle: 0.6))
    #expect(Offscreen.ink(rows, in: CGRect(x: 30, y: 60, width: 580, height: 800)) > 0.01, "the rows")
    // The catalog's Services are these rows, and a row opens its extension's sheet.
    #expect(m.catalogExtension(Self.id(.token)) != nil)
  }

  /// A service's name and icon (Memory, data health, a connector's row) and the catalog's one-line blurb come from the
  /// descriptions: the server's list as last read, else the bundled catalogue; never from a table of ids.
  @Test func namesIconsAndTheBlurbComeFromTheDescriptions() throws {
    let cat = try #require(Extensions.bundled?.extensions.first { !$0.custom })
    var e = cat
    e.title = "Example Renamed"
    e.icon = .init(sf: "star", material: "star")
    Extensions.remember(Extensions(extensions: [e]))
    defer { Extensions.remember(Extensions(extensions: Extensions.bundled?.extensions ?? [])) }
    #expect(HealthWords.source(cat.id) == "Example Renamed" && MemoryImportText.name(cat.id) == "Example Renamed")
    #expect(MemoryImportText.name("cx-" + cat.id) == "Example Renamed")
    #expect(MoreConnectorRow.symbol(cat.id) == "star")
    #expect(MoreConnectorsSection.blurb == "Example Renamed, your own MCP server and more.")
    // nil and the bundled stand-in forget the last server's list (a new server, signed out): the catalogue's again.
    Extensions.remember(nil)
    #expect(HealthWords.source(cat.id) == cat.title)
    Extensions.remember(Extensions(extensions: [e]))
    Extensions.remember(Extensions(extensions: [], isBundled: true))
    #expect(HealthWords.source(cat.id) == cat.title)
    // A new model (another server) starts from what it has: none read yet, nothing of the last one's.
    Extensions.remember(Extensions(extensions: [e]))
    _ = ConnectionsModel(backend: DemoBackend(wordDelay: 0))
    #expect(HealthWords.source(cat.id) == cat.title)
    // Only in the catalogue: its title; neither: the legacy words.
    Extensions.remember(Extensions(extensions: []))
    #expect(HealthWords.source(cat.id) == cat.title && MoreConnectorRow.symbol(cat.id) == ExtensionRow.symbol(cat))
    #expect(HealthWords.source("gmail") == "Gmail")
    #expect(MoreConnectorsSection.blurb == "Your own MCP server and more.", "a server that lists none names none")
  }

  /// Your Connectors with a catalogue extension that is off but still feeds memory: listed, saying what its memory
  /// holds (the old row's words); the demo's in-use ones are still there.
  static func yours() async throws -> (ConnectionsModel, String) {
    let m = await model(allBuilt: true)
    let list = try #require(m.list?.extensions?.extensions)
    let i = try #require(list.firstIndex { !$0.custom && m.list?[$0.id] == nil && !ExtensionLayout.inUse($0) })
    m.list?.extensions?.extensions[i].memory = .init(source: list[i].id, on: true, episodes: 42)
    return (m, list[i].title)
  }

  static func yoursView(_ m: ConnectionsModel) -> some View {
    Form { MoreConnectorsSection(model: m, more: m.list?.more ?? MoreConnections(connectors: [])) }.formStyle(.grouped)
  }

  @Test func yourConnectorsKeepsAnExtensionStillFeedingMemory() async throws {
    let (m, title) = try await Self.yours()
    let rows = try #require(m.list?.yourConnectors(m.list?.more))
    #expect(rows.contains { $0.id == m.list?.extensions?.extensions.first { $0.title == title }?.id })
    let e = try #require(m.list?.extensions?.extensions.first { $0.title == title })
    #expect(ExtensionRow.memory(e).map { ConnectorMemorySwitch.words($0) } == "42 days in memory")
    var none = e
    none.memory = .init(source: e.id, on: false)
    #expect(ExtensionRow.memory(none) == nil, "off with memory off: no hint")
    none.state = .connected
    #expect(ExtensionRow.memory(none) != nil, "connected: its memory's words, as the old row")
    let r = try #require(await Offscreen.draw(Self.yoursView(m), size: NSSize(width: 640, height: 1400), settle: 0.6))
    #expect(Offscreen.ink(r, in: CGRect(x: 30, y: 40, width: 580, height: 600)) > 0.01, "the rows")
  }

  /// The tallest sheet fits the smallest Settings window: its sections scroll, its title and Done stay on screen.
  @Test func theTallestSheetFitsTheSmallestWindow() async throws {
    let v = Self.sheet(try await Self.tall(), width: ExtensionSheet.width)
    let size = await ConnectMoreSnapshotTests.fitting(v, width: ExtensionSheet.width, look: .aqua, settle: 0.6)
    #expect(size.height <= Self.smallest.height, "the sheet is \(size.height) high")
    let r = try #require(await Offscreen.draw(v, size: NSSize(width: ExtensionSheet.width, height: Self.smallest.height), settle: 0.6))
    #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "its title")
    #expect(Offscreen.ink(r, in: CGRect(x: ExtensionSheet.width - 90, y: size.height - 50, width: 70, height: 30)) > 0.02, "Done, on screen")
  }

  /// The service's page (embedded-web) sits inside the Mac sheet's scrolling sections and takes the wheel over itself:
  /// wherever the sections are scrolled, `sheetsOwn` of the scroll area is still the sheet's own, and the wheel there
  /// goes to the sheet's scroll view. Measured in a window: the views under the pointer and their responders, as AppKit
  /// routes a wheel (a synthetic wheel scrolls nothing here: the builder's session has no screen).
  @Test func theWebPageLeavesTheSheetScrollable() async throws {
    let m = await Self.model(allBuilt: true)
    let s = ExtensionSheetModel(id: Self.id(.embeddedWeb), connections: m, demo: false)
    await s.signIn(try #require(s.current?.ways.first)) { _ in }
    #expect(s.current?.login != nil, "the page's sign-in waits")
    let size = NSSize(width: ExtensionSheet.width, height: Self.smallest.height)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: Self.sheet(s, width: size.width).frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(nanoseconds: 800_000_000)
    host.layoutSubtreeIfNeeded()
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    let web = try #require(all(host).first { $0 is WKWebView }, "the page is in the sheet")
    let scroll = try #require(all(host).compactMap { $0 as? NSScrollView }.first { web.isDescendant(of: $0) })
    let clip = scroll.contentView
    func area() -> NSRect { clip.convert(clip.bounds, to: nil) }
    func page() -> NSRect { web.convert(web.bounds, to: nil) }
    #expect(page().height <= area().height - ExtensionSheet.sheetsOwn, "the page is \(page().height) high in a \(area().height) area")
    // Every position the sections can scroll to: what of the area the page does not cover.
    let docHeight = scroll.documentView?.frame.height ?? 0
    var least = CGFloat.infinity, worst: CGFloat = 0
    let bottom = max(0, docHeight - clip.bounds.height)
    for y in stride(from: CGFloat(0), through: bottom, by: 4) {
      clip.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(clip)
      let own = area().height - area().intersection(page()).height
      if own < least { least = own; worst = y }
    }
    #expect(least >= ExtensionSheet.sheetsOwn, "at most \(least) pt of the area is the sheet's own")
    // There, the wheel over the sheet's own part goes to the sheet's scroll view (AppKit sends it to the view under
    // the pointer, then up its responders); over the page it goes to the page.
    clip.scroll(to: NSPoint(x: 0, y: worst)); scroll.reflectScrolledClipView(clip)
    let a = area(), p = page()
    let ownPoint = a.maxY - p.maxY > p.minY - a.minY ? NSPoint(x: a.midX, y: (a.maxY + max(p.maxY, a.minY)) / 2)
      : NSPoint(x: a.midX, y: (a.minY + min(p.minY, a.maxY)) / 2)
    #expect(!p.contains(ownPoint) && a.contains(ownPoint))
    let frame = try #require(host.superview)
    func wheelGoesTo(_ point: NSPoint) -> NSResponder? {
      var r: NSResponder? = host.hitTest(frame.convert(point, from: nil))
      while let x = r, !(x is WKWebView), x !== scroll { r = x.nextResponder }
      return r
    }
    #expect(wheelGoesTo(ownPoint) === scroll, "the wheel beside the page scrolls the sheet")
    #expect(wheelGoesTo(NSPoint(x: p.midX, y: p.midY)) is WKWebView, "the wheel over the page is the page's")
    print("theWebPageLeavesTheSheetScrollable: area \(a.height), page \(p.height), the sheet's own at least \(least) pt")
  }

  /// A row the server shows before it moves (read-only), as the Android app shows it: its state's word in the badge and
  /// the server's whole text, nothing to tap, its sheet only its header; nothing of its state once the page is left,
  /// until the server answers again.
  @Test func aRowShownBeforeItMovesIsReadOnly() async throws {
    let m = await Self.model(allBuilt: false)
    let e = try #require(m.catalogExtension(Self.shown))
    #expect(ExtensionLayout.readOnly(e) && (m.services ?? []).contains { $0.id == Self.shown })
    #expect(ExtensionRow.shownBadge(e, m).text == "Connected" && ExtensionRow.shownBadge(e, m).tone == .good)
    #expect(ExtensionRow.detail(e, known: true) == e.detail && ExtensionSheet.headerLine(e, known: true) == e.detail, "the whole text")
    var needs = e
    needs.state = .needsSignin
    #expect(ExtensionRow.badge(needs).text == "Needs sign-in" && ExtensionRow.badge(needs).tone == .off, "a sign-in it needs is not a failure")
    m.stop()
    #expect(ExtensionRow.shownBadge(e, m).text == "Not confirmed yet" && ExtensionRow.unconfirmed(e, m))
    await m.load()
    #expect(!ExtensionRow.unconfirmed(e, m))
    let size = NSSize(width: ExtensionSheet.width, height: 600)
    let r = try #require(await Offscreen.draw(Self.sheet(ExtensionSheetModel(id: Self.shown, connections: m, demo: true), width: size.width), size: size, settle: 0.4))
    #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 50, width: size.width - 40, height: 200)) > 0.01, "its words")
  }

  /// Signed in but turned off: Off, whatever the server's sentence.
  @Test func turnedOffIsOff() async throws {
    let m = await Self.model(allBuilt: true)
    var e = try #require(m.catalogExtension(Self.id(.token)))
    e.state = .connected
    e.on = true
    e.detail = "Signed in as a workspace."
    #expect(ExtensionRow.badge(e).text == "Connected")
    e.on = false
    #expect(ExtensionRow.badge(e).text == "Off" && ExtensionRow.badge(e).tone == .off && ExtensionRow.detail(e, known: true) == nil)
  }

  /// The sheet's line beside its badge says each thing once; the row keeps the server's line as it is.
  @Test func theHeaderSaysEachThingOnce() async throws {
    let m = await Self.model(allBuilt: true)
    let s = ExtensionSheetModel(id: Self.id(.token), connections: m, demo: true)
    await s.signIn(try #require(s.current?.ways.first), values: ["token": "DemoToken-" + String(repeating: "x", count: 16)]) { _ in }
    var e = try #require(s.current)
    let name = try #require(e.accounts.first?.name)
    #expect(ExtensionRow.detail(e, known: true) == "Connected: \(name)", "the row: the server's line")
    #expect(ExtensionSheet.headerLine(e, known: true) == nil, "the sheet: \(name) is under Signed in as")
    e.detail = "Connected: \(name). Its link ends in 7 days."
    #expect(ExtensionSheet.headerLine(e, known: true) == "\(name). Its link ends in 7 days.")
    e.detail = "Its link ends in 7 days."
    #expect(ExtensionSheet.headerLine(e, known: true) == "Its link ends in 7 days.")
    e.detail = "Connected"
    #expect(ExtensionSheet.headerLine(e, known: true) == nil)
  }

  /// [view] in a window of [size], its scrolling sections scrolled to their end.
  static func drawAtTheEnd(_ view: some View, size: NSSize, look: NSAppearance.Name) async -> NSBitmapImageRep? {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: look)
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, look == .darkAqua ? .dark : .light))
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try? await Task.sleep(nanoseconds: 600_000_000)
    host.layoutSubtreeIfNeeded()
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    if let scroll = all(host).compactMap({ $0 as? NSScrollView }).first, let doc = scroll.documentView {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - scroll.contentView.bounds.height)))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    try? await Task.sleep(nanoseconds: 300_000_000)
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
  }

  @Test func pictures() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let scenes = try await Self.scenes()
    let m = await Self.model(allBuilt: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in Self.widths {
        try Offscreen.write(await Offscreen.draw(Self.rows(m), size: NSSize(width: width, height: 1700), look: look, settle: 0.6),
                            "\(dir)/ext-rows-\(Int(width))-\(name).png")
      }
      for width in Self.sheetWidths {
        for (file, s) in scenes {
          let v = Self.sheet(s, width: width)
          let size = await ConnectMoreSnapshotTests.fitting(v, width: width, look: look, settle: 0.4)
          try Offscreen.write(await Offscreen.draw(v, size: size, look: look, settle: 0.4), "\(dir)/\(file)-\(Int(width))-\(name).png")
        }
      }
      let (yours, _) = try await Self.yours()
      for width in Self.widths {
        let v = Self.yoursView(yours)
        try Offscreen.write(await Offscreen.draw(v, size: NSSize(width: width, height: 1100), look: look, settle: 0.6),
                            "\(dir)/ext-your-connectors-\(Int(width))-\(name).png")
      }
      // The tallest sheet in the smallest Settings window, its sections scrolled to the top.
      let tall = try await Self.tall()
      try Offscreen.write(await Offscreen.draw(ZStack(alignment: .top) { Self.sheet(tall, width: ExtensionSheet.width) }.frame(width: Self.smallest.width),
                                               size: Self.smallest, look: look, settle: 0.6), "\(dir)/ext-tall-smallest-window-\(name).png")
      // ... and scrolled to its end: backup, settings, Turn Off.
      try Offscreen.write(await Self.drawAtTheEnd(ZStack(alignment: .top) { Self.sheet(tall, width: ExtensionSheet.width) }.frame(width: Self.smallest.width),
                                                  size: Self.smallest, look: look), "\(dir)/ext-tall-end-\(name).png")
    }
  }
}
