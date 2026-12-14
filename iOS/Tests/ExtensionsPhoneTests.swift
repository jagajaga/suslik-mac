import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// Settings ▸ Connections' services on the iPhone (the shared ExtensionRow and ExtensionSheet), on the demo backend, as
/// the Android app shows them: a service signed in offers another account; a row the server shows before it moves is
/// read-only, says its state's word and the server's whole text, and nothing of a state this visit has not confirmed.
// feature: connect.extensions
@MainActor @Suite struct ExtensionsPhoneTests {
  static func loaded() async -> ConnectionsModel {
    let m = ConnectionsModel(backend: DemoBackend(wordDelay: 0), fast: 60, slow: 60)
    await m.load()
    return m
  }

  @Test func aServiceSignedInOffersAnotherAccount() async throws {
    let m = await Self.loaded()
    let slack = try #require(m.catalogExtension("slack"))
    #expect(slack.state == .connected && !slack.accounts.isEmpty && ExtensionLayout.addsAccount(slack))
    let blocks = ExtensionLayout.blocks(slack, notBuilt: [])
    let way = try #require(blocks.first?.way)
    #expect(ExtensionLayout.blockTitle(way, first: true, signedIn: ExtensionLayout.addsAccount(slack)) == "Add another account")
    #expect(ExtensionRow.badge(slack).text == "Connected")
  }

  @Test func aRowShownBeforeItMovesIsReadOnlyAndConfirmedPerVisit() async throws {
    let m = await Self.loaded()
    let shown = try #require(m.catalogExtension("demo-calendar-copy"))
    #expect(ExtensionLayout.readOnly(shown))
    #expect(ExtensionRow.shownBadge(shown, m).text == "Connected" && ExtensionRow.detail(shown, known: true) == shown.detail)
    #expect(ExtensionSheet.headerLine(shown, known: true) == shown.detail, "the server's whole text")
    m.stop()
    #expect(ExtensionRow.shownBadge(shown, m).text == "Not confirmed yet", "left: nothing of the old state")
    await m.load()
    #expect(ExtensionRow.shownBadge(shown, m).text == "Connected")
    // The iPhone has no Secrets page: each key opens on a page of its own, and he comes back to check.
    #expect(ExtensionSheet.keysNote.hasPrefix("Each key opens on a page of its own.") && ExtensionSheet.keysNote.contains("come back here"))
  }
}
