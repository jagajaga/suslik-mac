import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The iPhone's Search tab, on the demo backend.
@MainActor @Suite struct SearchPhoneTests {
  // feature: search.universal
  /// Typing in the Search tab asks the server's /find (the model the Mac's column uses): the demo's person comes back in
  /// its group with a link to their page, and opening it is remembered as a recent result for the empty field.
  @Test func findsAndRemembers() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = SearchPaletteModel(backend: demo, history: nil, presentation: .list)
    m.debounce = 1_000_000
    m.recentsWhenEmpty = true
    m.query = "Marcus"
    await m.settleAll()
    let items = m.rows.compactMap(\.item)
    let marcus = try #require(items.first { $0.type == "person" }, "rows: \(m.rows.map(\.id))")
    #expect(marcus.link == .person("p_marcus"))
    #expect(m.groups.contains { $0.type == "person" })

    m.opened(marcus)
    m.query = ""
    await m.settleAll()
    #expect(m.rows.contains { if case .recentItem(let i) = $0 { i.ref == marcus.ref } else { false } }, "Recently Opened")
    #expect(m.rows.contains { if case .recentQuery("Marcus") = $0 { true } else { false } }, "Recent Searches")
  }
}
