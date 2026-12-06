import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI

/// The words a capture measures are the words on screen: a piece its scroll view keeps out of sight is not measured
/// where it would be (the catalog's last row, "Ask Suslik to connect another service", under the sheet's Done button
/// measured 1.00:1 against the empty sheet behind it and failed the Looks run, 5 Dec 2026).
@MainActor @Suite struct ContrastProbeScrollTests {
  @Test func aPieceScrolledOutOfSightIsNotMeasured() async throws {
    let probe = ContrastProbe()
    let list = ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Text("First row").contrastProbe("first")
        Color.clear.frame(height: 900)
        Text("Last row").contrastProbe("last")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(height: 200)
    .environment(\.contrastProbe, probe)
    _ = try #require(await Offscreen.draw(list, size: NSSize(width: 300, height: 200), settle: 0.5))
    #expect(probe.frames["last"] != nil, "laid out")
    #expect(probe.scrolledOut.contains("last"), "below the scroll view's sight")
    #expect(!probe.scrolledOut.contains("first"))
    #expect(Set(probe.visibleFrames.keys) == ["first"])
  }
}
