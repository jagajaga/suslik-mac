import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

// feature: contours.review
// feature: contours.edit
// feature: contours.floors
// feature: contours.quote
// feature: statements.edit
/// Memory ▸ Contours drawn whole on the demo server, every screen and each first-run state of the page, light and dark,
/// at a narrow detail column and a wide one: the title is drawn, and nothing is painted in the 20-point margins (a word,
/// a button or a card too wide for the column would be). `SUSLIK_SNAPSHOTS=DIR swift test --filter ContourLooksTests`
/// writes the pictures.
@MainActor @Suite(.serialized) struct ContourLooksTests {
  static let screens: [(ContoursPage.State, ContourRoute, String, String?)] = [
    (.start, .page, "start", nil), (.proposing, .page, "proposing", nil), (.proposal, .proposal, "proposal", nil),
    (.floors, .floors, "floors", nil), (.labelling, .page, "labelling", nil), (.ready, .page, "ready", nil),
    (.ready, .contour("ct_mn2r5wpa"), "contour", nil), (.ready, .review("ct_mn2r5wpa"), "review", nil),
    (.ready, .review("unsorted"), "unsorted", nil), (.ready, .quote("ct_ts5v4nby"), "quote", "query:Alex"), (.ready, .statements, "statements", nil),
  ]

  @Test(arguments: [440, 820] as [CGFloat]) func everyScreenDrawsWithinItsMargins(width: CGFloat) async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for (state, route, name, first) in Self.screens {
      let demo = DemoBackend(wordDelay: 0)
      await demo.showContours(state)
      let model = ContoursModel(backend: demo)
      await model.load()
      for (look, lookName) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        ContoursPlace.captureFirst = first
        let view = ContoursPlace(model: model, route: route, open: { _ in }, back: {}).padding(20).frame(width: width, alignment: .topLeading)
          .frame(maxHeight: .infinity, alignment: .top)
        // Taller than any of its screens (the proposal's six cards are longer than a window), drawn from the top.
        let height: CGFloat = route == .proposal ? 2400 : 1500
        let rep = try #require(await Offscreen.draw(view, size: NSSize(width: width, height: height), look: look, settle: 1.2), "\(name)")
        if let dir { try Offscreen.write(rep, "\(dir)/contours-\(name)-\(Int(width))-\(lookName).png") }
        #expect(Offscreen.ink(rep, in: CGRect(x: 20, y: 16, width: width - 40, height: 40)) > 0.01, "\(name) \(width) \(lookName): the title")
        #expect(Offscreen.ink(rep, in: CGRect(x: 0, y: 0, width: 16, height: height)) < 0.0005, "\(name) \(width) \(lookName): the left margin")
        #expect(Offscreen.ink(rep, in: CGRect(x: width - 16, y: 0, width: 16, height: height)) < 0.0005, "\(name) \(width) \(lookName): the right margin")
      }
    }
  }
}
