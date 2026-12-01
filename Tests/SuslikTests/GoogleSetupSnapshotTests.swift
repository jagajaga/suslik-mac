import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The guided Google setup drawn offscreen against the demo server: every step of both ways through, light and dark,
/// each at the height it takes (`SUSLIK_SNAPSHOTS=DIR swift test --filter GoogleSetupSnapshotTests`), and Settings ▸
/// Connections at two widths with Google not set up yet. Without the variable it still draws each step and checks that
/// its title and words are drawn. feature: connect.google_setup
@MainActor @Suite(.serialized) struct GoogleSetupSnapshotTests {
  /// The height a sheet takes, as its window would be sized (fittingSize).
  static func height(_ v: AnyView) -> CGFloat {
    let h = NSHostingView(rootView: v.frame(width: 540))
    return max(200, ceil(h.fittingSize.height))
  }

  @Test func everyStepDrawsItsWords() async throws {
    for s in await GoogleSetupPictures.shots() {
      let h = Self.height(s.view)
      let r = try #require(await Offscreen.draw(s.view.frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: 540, height: h), settle: 0.4))
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "\(s.name): its title")
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 44, width: 500, height: min(140, h - 100))) > 0.01, "\(s.name): its words")
    }
  }

  @Test func pictures() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for s in await GoogleSetupPictures.shots() {
        let h = Self.height(s.view)
        try Offscreen.write(await Offscreen.draw(s.view.frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: 540, height: h), look: look, settle: 0.6),
                            "\(dir)/google-setup-\(s.name)-\(name).png")
      }
      // Settings ▸ Connections with Google not set up yet: its row offers the setup.
      let demo = DemoBackend(wordDelay: 0)
      await demo.demoGoogleSetup(fresh: true)
      let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
      await m.load()
      for width in [640, 960] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: width, height: 760), look: look, settle: 0.8),
                            "\(dir)/google-setup-connections-\(Int(width))-\(name).png")
      }
      // A Data health card of a Google part while Google is not set up: the setup one click away.
      MemoryImportFeed.shared.show(nil, connections: m.list)
      let card = CatalogCard(entry: GraphHealth.CatalogEntry(id: "gmail", label: "Gmail", inGraph: false, status: "off", note: "Not connected yet"))
      for width in [260, 360] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(card.padding(12), size: NSSize(width: width, height: 130), look: look, settle: 0.5),
                            "\(dir)/google-setup-health-card-\(Int(width))-\(name).png")
      }
      MemoryImportFeed.shared.show(nil)
    }
  }

  /// The Google page's accesses and the assistant's Gmail and Calendar switches, light and dark, at two widths each
  /// (feature: connect.google_setup, connect.modules).
  @Test func accessPictures() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [540, 680] as [CGFloat] {
        for s in await GoogleSetupPictures.accessShots() {
          let h = max(200, ceil(NSHostingView(rootView: s.view.frame(width: width)).fittingSize.height))
          try Offscreen.write(await Offscreen.draw(s.view.frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: width, height: h), look: look, settle: 0.6),
                              "\(dir)/google-\(s.name)-\(Int(width))-\(name).png")
        }
      }
    }
  }
}
