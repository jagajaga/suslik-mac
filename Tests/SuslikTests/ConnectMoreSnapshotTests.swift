import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The first run's "Connect your sources", the catalog, a connector's form, his own MCP server's sheet and Settings ▸
/// Connections' More Connectors drawn offscreen against the demo server, light and dark, at two widths where the view
/// has a width of its own (`SUSLIK_SNAPSHOTS=DIR swift test --filter ConnectMoreSnapshotTests`). Without the variable
/// it still draws them and checks that their words are drawn. feature: connect.list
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

  static func top(_ v: some View) -> some View { v.frame(maxHeight: .infinity, alignment: .top) }

  @Test func eachDrawsItsWords() async throws {
    let m = await Self.model()
    let views: [(String, AnyView, NSSize)] = [
      ("step", AnyView(Self.top(ConnectSourcesSheet(model: m, server: "demo", memory: Self.memory()))), NSSize(width: 580, height: 560)),
      ("catalog", AnyView(Self.top(ConnectorCatalogSheet(model: m, close: {}))), NSSize(width: 580, height: 720)),
      ("slack", AnyView(Self.top(MoreConnectorSheet(id: "slack", model: m, close: {}))), NSSize(width: 480, height: 600)),
      ("custom", AnyView(Self.top(CustomServerSheet(model: m, close: {}))), NSSize(width: 480, height: 520)),
    ]
    for (name, v, size) in views {
      let r = try #require(await Offscreen.draw(v, size: size, settle: 0.6))
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "\(name): its title")
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 50, width: size.width - 40, height: 200)) > 0.01, "\(name): its words")
    }
    let page = try #require(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: 640, height: 1600), settle: 0.8))
    #expect(Offscreen.ink(page, in: CGRect(x: 30, y: 1000, width: 580, height: 500)) > 0.01, "More Connectors, under the switches")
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
      let demo = DemoBackend(wordDelay: 0)
      let m = await Self.model(demo)
      let mem = Self.memory()
      mem.skip("whatsapp", on: "demo")
      // The step: Google connected, Telegram not connected, WhatsApp skipped; then Telegram signing in (its QR code
      // waits in its sheet) and nothing skipped.
      try await shot("setup-step-sheet", Self.top(ConnectSourcesSheet(model: m, server: "demo", memory: mem)), NSSize(width: 580, height: 520))
      for width in [640, 900] as [CGFloat] {
        try await shot("setup-step-card-\(Int(width))", Self.top(SetupScreen { SourcesFirstRun(model: m, server: "demo") } footer: { EmptyView() }),
                       NSSize(width: width, height: 560))
      }
      await demo.showConnectLogin("telegram", "qr")
      await m.load()
      try await shot("setup-step-signing-in", Self.top(ConnectSourcesSheet(model: m, server: "demo", memory: Self.memory())), NSSize(width: 580, height: 520))
      await demo.showConnectLogin("telegram", "none")
      await m.load()
      // Offline: the last list known, one plain line, Connect off, Skip and Done still there.
      let away = await Self.offline()
      try await shot("setup-step-offline-sheet", Self.top(ConnectSourcesSheet(model: away, server: "demo", memory: Self.memory())),
                     NSSize(width: 580, height: 560), settle: 0.4)
      for width in [640, 900] as [CGFloat] {
        try await shot("setup-step-offline-card-\(Int(width))",
                       Self.top(SetupScreen { SourcesFirstRun(model: away, server: "demo") } footer: { EmptyView() }), NSSize(width: width, height: 600), settle: 0.4)
      }
      // First-ever open: the shipped catalog, before the server answered.
      let shipped = ConnectionsModel(backend: DemoUnreachable(), bundled: true)
      try await shot("catalog-shipped", Self.top(ConnectorCatalogSheet(model: shipped, close: {}).environment(\.openLocalTools) {}), NSSize(width: 580, height: 760), settle: 0.4)
      try await shot("catalog", Self.top(ConnectorCatalogSheet(model: m, close: {}).environment(\.openLocalTools) {}), NSSize(width: 580, height: 760))
      try await shot("catalog-offline", Self.top(ConnectorCatalogSheet(model: away, close: {}).environment(\.openLocalTools) {}), NSSize(width: 580, height: 760), settle: 0.4)
      try await shot("form-slack", Self.top(MoreConnectorSheet(id: "slack", model: m, close: {})), NSSize(width: 480, height: 560))
      await demo.showMoreConnector("garmin", "waiting")
      await m.load()
      try await shot("form-garmin-code", Self.top(MoreConnectorSheet(id: "garmin", model: m, close: {})), NSSize(width: 480, height: 420))
      await demo.showMoreConnector("garmin", "reset")
      await m.load()
      try await shot("custom-mcp", Self.top(CustomServerSheet(model: m, close: {})), NSSize(width: 480, height: 480))
      _ = await m.addCustom(name: "Broken", url: "https://\(DemoMore.unreachableHost)/mcp", header: "", value: "")
      try await shot("custom-mcp-refused", Self.top(CustomServerSheet(model: m, close: {})), NSSize(width: 480, height: 520))
      m.errors[ConnectionsModel.customKey] = nil
      for width in [640, 960] as [CGFloat] {
        try await shot("connections-more-\(Int(width))", ConnectionsSettings(model: m), NSSize(width: width, height: 1600), settle: 1)
      }
      try await shot("connections-offline-640", ConnectionsSettings(model: away), NSSize(width: 640, height: 700), settle: 0.4)
    }
  }
}
