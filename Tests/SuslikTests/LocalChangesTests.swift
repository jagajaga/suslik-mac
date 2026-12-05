import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// Settings ▸ Updates' local changes (feature: updates): the words of the count, each state, the waiting update and the
/// question before updating without a change.
@MainActor @Suite struct LocalChangesTests {
  @Test func theCountIsSingularForOne() throws {
    let en = try PluralGuardTests.lproj("en")
    #expect(LocalChangesRows.countTitle(1, bundle: en) == "1 local change")
    #expect(LocalChangesRows.countTitle(3, bundle: en) == "3 local changes")
  }

  @Test func eachStateHasItsLabel() {
    #expect(LocalChangesRows.stateBadge(.applied).0 == "Applied" && LocalChangesRows.stateBadge(.applied).1 == .good)
    #expect(LocalChangesRows.stateBadge(.retired).0 == "In the release now")
    #expect(LocalChangesRows.stateBadge(.blocked).0 == "Blocks the update" && LocalChangesRows.stateBadge(.blocked).1 == .warn)
    #expect(LocalChangesRows.stateBadge(.dropped).0 == "Left out at the next update")
  }

  @Test func theWaitingLineNamesTheReleaseAndTheChange() throws {
    let local = UpdatesInfo.Demo.local
    let w = try #require(local.waiting)
    #expect(LocalChangesRows.waitingLine(w, local) == "Update to v1.3.0 is waiting: Retry Gmail sync after a timeout conflicts with it")
    // A change the list does not have: its id.
    let unknown = UpdatesInfo.Local.Waiting(release: "v1.4.0", patch: "09-gone")
    #expect(LocalChangesRows.waitingLine(unknown, local) == "Update to v1.4.0 is waiting: one of your own changes conflicts with it")
    #expect(LocalChangesRows.dropQuestion(local.changes[0], w) == "Update to v1.3.0 without “Retry Gmail sync after a timeout”?")
  }
}
