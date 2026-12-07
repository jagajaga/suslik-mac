import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The first run's "Connect your sources", the catalog ("+ Add a Service"), a connector's form (Slack's, Garmin's code,
/// Oura's ways to sign in and its memory switch), a proposed connector's approval sheet (Air quality, and Withings' token), his own MCP server's
/// sheet, Settings ▸ Connections' "Your Connectors" and Memory's sources drawn offscreen against the demo server, light
/// and dark, at two widths where the view has a width of its own (`SUSLIK_SNAPSHOTS=DIR swift test --filter
/// ConnectMoreSnapshotTests`). Without the variable it still draws them and checks that their words are drawn.
/// feature: connect.list
@MainActor @Suite struct ConnectMoreSnapshotTests {
  static func model(_ demo: DemoBackend = DemoBackend(wordDelay: 0)) async -> ConnectionsModel {
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    return m
  }

  /// The last list known, the server away: polling has given up.
  static func offline() async -> ConnectionsModel {
    let m = ConnectionsModel(backend: DemoUnreachable(), fast: 0.01, slow: 0.01, seed: await model().list)
    await m.poll()
    return m
  }

  static func memory() -> SourcesStepMemory { SourcesStepMemory(defaults: UserDefaults(suiteName: "sources-\(UUID().uuidString)")!) }

  /// The size a sheet takes at [width]: its own height, measured once it has loaded.
  static func fitting(_ v: some View, width: CGFloat, look: NSAppearance.Name, settle: Double) async -> NSSize {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 1200), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: look)
    let host = NSHostingView(rootView: v.frame(width: width))
    host.frame = NSRect(x: 0, y: 0, width: width, height: 1200)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
    host.layoutSubtreeIfNeeded()
    return NSSize(width: width, height: ceil(host.fittingSize.height))
  }

  static func top(_ v: some View) -> some View { v.frame(maxHeight: .infinity, alignment: .top) }

  @Test func eachDrawsItsWords() async throws {
    let m = await Self.model()
    let views: [(String, AnyView, NSSize)] = [
      ("step", AnyView(Self.top(ConnectSourcesSheet(model: m, server: "demo", memory: Self.memory()))), NSSize(width: 580, height: 560)),
      ("catalog", AnyView(Self.top(ConnectorCatalogSheet(model: m, close: {}))), NSSize(width: 580, height: 720)),
      ("slack", AnyView(Self.top(MoreConnectorSheet(id: "slack", model: m, close: {}))), NSSize(width: 480, height: 600)),
      ("custom", AnyView(Self.top(CustomServerSheet(model: m, close: {}))), NSSize(width: 480, height: 520)),
      ("oura", AnyView(Self.top(MoreConnectorSheet(id: "oura", model: m, close: {}))), NSSize(width: 480, height: 520)),
      ("approval", AnyView(Self.top(ConnectorApprovalSheet(id: "air-quality", model: m, close: {}))), NSSize(width: 540, height: 600)),
    ]
    for (name, v, size) in views {
      let r = try #require(await Offscreen.draw(v, size: size, settle: 0.6))
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "\(name): its title")
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 50, width: size.width - 40, height: 200)) > 0.01, "\(name): its words")
    }
    let page = try #require(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: 640, height: 1600), settle: 0.8))
    #expect(Offscreen.ink(page, in: CGRect(x: 30, y: 1000, width: 580, height: 500)) > 0.01, "Your Connectors, under the switches")
  }

  /// Memory's sources against the demo, as the page gathers them: the server's order, Oura's memory switch.
  static func memorySources(_ demo: DemoBackend, paused: Bool = false) async throws -> some View {
    let status = paused ? try MemoryImport.parse(MemoryImport.json(.pausedMonthlyLimit)) : try await demo.memoryImport()
    let o = MemoryOverview(memoryImport: status, connections: try await demo.connections(), health: nil)
    return MemorySources(sources: o.sources, backend: demo).padding(20).frame(maxHeight: .infinity, alignment: .top)
  }

  /// "Your Connectors" lists what he connected, his own and what waits for his approval, and ends with "+ Add a
  /// Service"; the catalog has its three groups; Oura's sheet offers its two ways in order; the approval sheet shows the
  /// server's summary; Memory lists Oura as a source.
  @Test func theFrameworkDrawsItsParts() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = await Self.model(demo)
    let more = try #require(m.list?.more)
    #expect(more.touched.map(\.id) == ["slack", "flights", "oura", "my-weather", "reading-list", "example"] && more.proposals.map(\.title) == ["Air quality", "Withings", "Garmin week"])
    #expect(MoreConnectorRow.badge(try #require(more["oura"])).text == "Connected")
    #expect(MoreConnectorRow.action(try #require(more["oura"])) == "Details…")
    #expect(ConnectorMemorySwitch.words(.init(on: true, episodes: 412)) == "412 days in memory")
    #expect(ConnectorMemorySwitch.words(.init(on: false, ready: 1240)).hasPrefix("Off: 1") && ConnectorMemorySwitch.words(.init(on: false, ready: 1240)).contains("240 entries"))
    // On the Memory page a connector is a row like the others: a badge, a progress line, one button.
    #expect(ConnectorMemoryText.progress(.init(on: true, episodes: 412, ready: 828)) == "412 of 1\u{202F}240 days imported"
            || ConnectorMemoryText.progress(.init(on: true, episodes: 412, ready: 828)).hasPrefix("412 of 1"))
    #expect(ConnectorMemoryText.progress(.init(on: false, ready: 1240)).hasSuffix("240 days ready"))
    var signedOut = try #require(more["oura"])
    signedOut.needsSignin = true
    #expect(MoreConnectorRow.badge(signedOut) == (String(localized: "Sign in again"), .warn) && MoreConnectorRow.action(signedOut) == "Sign In Again…")
    await demo.showMoreConnector("oura", "off")
    await m.load()
    let oura = try #require(m.connector("oura"))
    #expect(MoreConnectorSheet.signsIn(oura) && MoreConnectorSheet.sending(oura)?.kind == .token)
    let sheet = try #require(await Offscreen.draw(Self.top(MoreConnectorSheet(id: "oura", model: m, close: {})), size: NSSize(width: 480, height: 560)))
    #expect(Offscreen.ink(sheet, in: CGRect(x: 20, y: 100, width: 440, height: 300)) > 0.01, "its two ways in")
    let mem = try #require(await Offscreen.draw(try await Self.memorySources(demo), size: NSSize(width: 640, height: 520)))
    #expect(Offscreen.ink(mem, in: CGRect(x: 20, y: 20, width: 600, height: 300)) > 0.01, "the sources")
  }

  /// The step's rows: Google connected (its account), Telegram not connected, WhatsApp skipped; Skip is remembered for
  /// the server, and the rows come from the existing connections.
  @Test func theStepShowsEachState() async throws {
    let m = await Self.model()
    let mem = Self.memory()
    mem.skip("whatsapp", on: "demo")
    #expect(ConnectSources.badge(try #require(m["google"]), active: false, skipped: false).text == "Connected")
    #expect(ConnectSources.badge(try #require(m["whatsapp"]), active: false, skipped: true).text == "Skipped")
    #expect(ConnectSources.badge(try #require(m["telegram"]), active: false, skipped: false).text == "Not connected")
    #expect(ConnectSources.badge(try #require(m["telegram"]), active: true, skipped: true).text == "Signing in")
    #expect(ConnectSources.account(try #require(m["google"])) == "alex@example.com")
    let rep = try #require(await Offscreen.draw(Self.top(ConnectSourcesSheet(model: m, server: "demo", memory: mem)), size: NSSize(width: 580, height: 560)))
    #expect(Offscreen.ink(rep, in: CGRect(x: 20, y: 60, width: 540, height: 360)) > 0.01)
    // A shipped catalog says nothing of states.
    let shipped = ConnectionsModel(backend: DemoUnreachable(), bundled: true)
    #expect(!shipped.known && shipped.list?["google"] != nil)
  }

  @Test func pictures() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      func shot(_ file: String, _ v: some View, _ size: NSSize, settle: Double = 0.8) async throws {
        try Offscreen.write(await Offscreen.draw(v, size: size, look: look, settle: settle), "\(dir)/\(file)-\(name).png")
      }
      // A sheet at its own fitting height (its width is fixed), the padding all round and nothing under it.
      func sheet(_ file: String, _ v: some View, _ width: CGFloat, settle: Double = 0.8) async throws {
        let size = await Self.fitting(v, width: width, look: look, settle: settle)
        try Offscreen.write(await Offscreen.draw(v, size: size, look: look, settle: settle), "\(dir)/\(file)-\(name).png")
      }
      let demo = DemoBackend(wordDelay: 0)
      let m = await Self.model(demo)
      let mem = Self.memory()
      mem.skip("whatsapp", on: "demo")
      // The step: Google connected, Telegram not connected, WhatsApp skipped; then Telegram signing in (its QR code
      // waits in its sheet) and nothing skipped.
      try await sheet("setup-step-sheet", Self.top(ConnectSourcesSheet(model: m, server: "demo", memory: mem)), 580)
      for width in [640, 900] as [CGFloat] {
        try await shot("setup-step-card-\(Int(width))", Self.top(SetupScreen { SourcesFirstRun(model: m, server: "demo") } footer: { EmptyView() }),
                       NSSize(width: width, height: 560))
      }
      await demo.showConnectLogin("telegram", "qr")
      await m.load()
      try await sheet("setup-step-signing-in", Self.top(ConnectSourcesSheet(model: m, server: "demo", memory: Self.memory())), 580)
      await demo.showConnectLogin("telegram", "none")
      await m.load()
      // Offline: the last list known, one plain line, Connect off, Skip and Done still there.
      let away = await Self.offline()
      try await sheet("setup-step-offline-sheet", Self.top(ConnectSourcesSheet(model: away, server: "demo", memory: Self.memory())),
                     580, settle: 0.4)
      for width in [640, 900] as [CGFloat] {
        try await shot("setup-step-offline-card-\(Int(width))",
                       Self.top(SetupScreen { SourcesFirstRun(model: away, server: "demo") } footer: { EmptyView() }), NSSize(width: width, height: 600), settle: 0.4)
      }
      // First-ever open: the shipped catalog, before the server answered.
      let shipped = ConnectionsModel(backend: DemoUnreachable(), bundled: true)
      try await shot("catalog-shipped", Self.top(ConnectorCatalogSheet(model: shipped, close: {}).environment(\.openLocalTools) {}), NSSize(width: 580, height: 1010), settle: 0.4)
      try await shot("catalog", Self.top(ConnectorCatalogSheet(model: m, close: {}).environment(\.openLocalTools) {}), NSSize(width: 580, height: 1010))
      try await shot("catalog-offline", Self.top(ConnectorCatalogSheet(model: away, close: {}).environment(\.openLocalTools) {}), NSSize(width: 580, height: 1010), settle: 0.4)
      try await sheet("form-slack", Self.top(MoreConnectorSheet(id: "slack", model: m, close: {})), 480)
      await demo.showMoreConnector("garmin", "waiting")
      await m.load()
      try await sheet("form-garmin-code", Self.top(MoreConnectorSheet(id: "garmin", model: m, close: {})), 480)
      await demo.showMoreConnector("garmin", "reset")
      await m.load()
      // The connector framework: "+ Add a Service" (Built In, Services, Your Own), Oura's ways in (and without its
      // application's keys yet), Oura connected (its memory, last fetch, Disconnect), the approval sheet (and its
      // definition open), "Your Connectors" and Memory's sources at two widths.
      try await shot("add-a-service", Self.top(ConnectorCatalogSheet(model: m, close: {}).environment(\.openLocalTools) {}.environment(\.askSuslik) { _ in }),
                     NSSize(width: 580, height: 1010))
      await demo.showMoreConnector("oura", "off")
      await m.load()
      try await sheet("oura-sign-in", Self.top(MoreConnectorSheet(id: "oura", model: m, close: {})), 480)
      await demo.showMoreConnector("oura", "nokeys")
      await m.load()
      try await sheet("oura-no-keys", Self.top(MoreConnectorSheet(id: "oura", model: m, close: {})), 480)
      await demo.showMoreConnector("oura", "reset")
      await m.load()
      try await sheet("oura-connected", Self.top(MoreConnectorSheet(id: "oura", model: m, close: {})), 480)
      let approval = ConnectorApproval(id: "air-quality", connections: m,
                                       changes: ConnectorChanges(secrets: SecretsModel(backend: demo, signer: PictureSigner()), demoSetUpCode: DemoSecrets.code))
      await approval.load()
      try await sheet("approval", Self.top(ConnectorApprovalSheet(flow: approval)), 540)
      try await sheet("approval-definition", Self.top(ConnectorApprovalSheet(flow: approval, shown: .definition)), 540)
      let withings = ConnectorApproval(id: "my-withings", connections: m,
                                       changes: ConnectorChanges(secrets: SecretsModel(backend: demo, signer: PictureSigner()), demoSetUpCode: DemoSecrets.code))
      await withings.load()
      try await sheet("approval-token", Self.top(ConnectorApprovalSheet(flow: withings)), 540)
      for width in [640, 900] as [CGFloat] {
        try await shot("your-connectors-\(Int(width))", ConnectionsSettings(model: m), NSSize(width: width, height: 1560), settle: 1)
      }
      // Weather was approved earlier: its memory is off and its days are ready. Oura imports; then the import paused by the monthly limit.
      for width in [640, 900] as [CGFloat] {
        try await shot("memory-sources-\(Int(width))", try await Self.memorySources(demo), NSSize(width: width, height: 360))
        try await shot("memory-sources-paused-\(Int(width))", try await Self.memorySources(demo, paused: true), NSSize(width: width, height: 400))
      }
      try await sheet("custom-mcp", Self.top(CustomServerSheet(model: m, close: {})), 480)
      _ = await m.addCustom(name: "Broken", url: "https://\(DemoMore.unreachableHost)/mcp", header: "", value: "")
      try await sheet("custom-mcp-refused", Self.top(CustomServerSheet(model: m, close: {})), 480)
      m.errors[ConnectionsModel.customKey] = nil
      for width in [640, 960] as [CGFloat] {
        try await shot("connections-more-\(Int(width))", ConnectionsSettings(model: m), NSSize(width: width, height: 1600), settle: 1)
      }
      try await shot("connections-offline-640", ConnectionsSettings(model: away), NSSize(width: 640, height: 700), settle: 0.4)
    }
  }

  // MARK: His add-ons

  static func approval(_ demo: DemoBackend, _ m: ConnectionsModel) async -> ConnectorApproval {
    let a = ConnectorApproval(id: "p00000000000000a1", connections: m,
                              changes: ConnectorChanges(secrets: SecretsModel(backend: demo, signer: PictureSigner()), demoSetUpCode: DemoSecrets.code))
    await a.load()
    return a
  }

  /// The row's badge and words, the sheet's run lines, and each part drawn: "Your Add-ons" on the page, an add-on's
  /// sheet (one that ran, one that failed), the approval sheet (passed, checking, failed). feature: connect.list
  @Test func addonsDraw() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = await Self.model(demo)
    let more = try #require(m.list?.more)
    let slack = try #require(more["my-slack-backup"]), bank = try #require(more["my-bank-mail"])
    #expect(AddonRow.badge(slack) == (String(localized: "On"), .good) && AddonRow.badge(bank) == (String(localized: "Failed"), .bad))
    var paused = slack
    paused.on = false; paused.state = .off; paused.detail = "Paused."
    #expect(AddonRow.badge(paused).text == String(localized: "Paused") && AddonRow.sameAsBadge(paused))
    // The last run's words are its line, not said twice.
    let slackAddon = try #require(slack.addon), bankAddon = try #require(bank.addon)
    #expect(!AddonDetails.showsDetail(slack, slackAddon) && !AddonDetails.showsDetail(bank, bankAddon))
    let runs = AddonDetails.runs(bank, try #require(bank.addon))
    #expect(runs.map(\.0) == ["Last run", "Next run"] && runs[0].1.first?.hasSuffix("(2000 notes, 50 MB).") == true)
    #expect(AddonDetails.runs(paused, try #require(paused.addon))[1].1 == [String(localized: "Paused: it runs again once you resume it.")])
    #expect(AddonDetails.changeStarter("Slack text backup") == "Change my add-on \"Slack text backup\": ")
    for (name, v, w) in [("slack", AnyView(Self.top(MoreConnectorSheet(id: "my-slack-backup", model: m, close: {}).environment(\.askSuslik) { _ in })), 480.0),
                         ("bank", AnyView(Self.top(MoreConnectorSheet(id: "my-bank-mail", model: m, close: {}))), 480.0),
                         ("approval", AnyView(Self.top(ConnectorApprovalSheet(flow: await Self.approval(demo, m)))), 540.0)] as [(String, AnyView, Double)] {
      let r = try #require(await Offscreen.draw(v, size: NSSize(width: w, height: 760), settle: 0.6))
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "\(name): its title")
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 60, width: w - 40, height: 400)) > 0.01, "\(name): its words")
    }
    let page = try #require(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: 640, height: 2200), settle: 0.8))
    #expect(Offscreen.ink(page, in: CGRect(x: 30, y: 900, width: 580, height: 600)) > 0.01, "Your Add-ons")
  }

  @Test func addonPictures() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      func sheet(_ file: String, _ v: some View, _ width: CGFloat, settle: Double = 0.8) async throws {
        let size = await Self.fitting(v, width: width, look: look, settle: settle)
        try Offscreen.write(await Offscreen.draw(v, size: size, look: look, settle: settle), "\(dir)/\(file)-\(name).png")
      }
      let demo = DemoBackend(wordDelay: 0)
      let m = await Self.model(demo)
      for width in [1180, 1600] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: width, height: 2400), look: look, settle: 1),
                            "\(dir)/addons-page-\(Int(width))-\(name).png")
      }
      try await sheet("addon-slack", Self.top(MoreConnectorSheet(id: "my-slack-backup", model: m, close: {}).environment(\.askSuslik) { _ in }), 480)
      try await sheet("addon-bank", Self.top(MoreConnectorSheet(id: "my-bank-mail", model: m, close: {}).environment(\.askSuslik) { _ in }), 480)
      let a = await Self.approval(demo, m)
      try await sheet("addon-approval", Self.top(ConnectorApprovalSheet(flow: a)), 540)
      try await sheet("addon-approval-code", Self.top(ConnectorApprovalSheet(flow: a, shown: .code)), 540)
      await demo.showMoreConnector("p00000000000000a1", "failed")
      await a.load()
      try await sheet("addon-approval-failed", Self.top(ConnectorApprovalSheet(flow: a)), 540)
      await demo.showMoreConnector("p00000000000000a1", "checking")
      await a.load()
      try await sheet("addon-approval-checking", Self.top(ConnectorApprovalSheet(flow: a)), 540, settle: 0.3)
    }
  }
}

