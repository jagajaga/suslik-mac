import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// Memory ▸ Contours on the iPhone: the shared screens pushed by route, each with the freshness of what it shows, on
/// the demo backend (invented contours and items).
@MainActor @Suite struct ContoursPhoneTests {
  // feature: contours.review
  // feature: contours.edit
  // feature: contours.floors
  // feature: contours.quote
  // feature: statements.edit
  /// The captures' screens open the route they name, in the demo state it needs; each screen's indicator is the
  /// freshness of what it shows.
  @Test func screensOpenTheirRoutes() {
    #expect(PhoneRoot.contourScreen("memory-contours-start")! == (.start, .page))
    #expect(PhoneRoot.contourScreen("memory-contour-proposal")! == (.proposal, .proposal))
    #expect(PhoneRoot.contourScreen("memory-contour-floors")! == (.floors, .floors))
    #expect(PhoneRoot.contourScreen("memory-contour-review-unsorted")! == (.ready, .review("unsorted")))
    #expect(PhoneRoot.contourScreen("memory-contour-ct_mn2r5wpa")! == (.ready, .contour("ct_mn2r5wpa")))
    #expect(PhoneRoot.contourScreen("memory-details") == nil)
    let m = ContoursModel(backend: DemoBackend(wordDelay: 0))
    #expect(ContourScreen.freshness(.floors, m) === m.floorsFresh)
    #expect(ContourScreen.freshness(.review("x"), m) === m.itemsFresh)
    #expect(ContourScreen.freshness(.statements, m) === m.statementsFresh)
  }

  /// A review answer on the phone leaves the queue at once and is kept by the server.
  @Test func anAnswerLeavesTheQueue() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = ContoursModel(backend: demo)
    await m.load()
    #expect(m.available == true && m.shown?.contours.isEmpty == false)
    await m.loadReview("ct_mn2r5wpa")
    let item = try #require(m.shownItems.first)
    await m.answer(item, .right)
    #expect(!m.shownItems.contains { $0.ref == item.ref } && m.queue.isEmpty)
  }
}
