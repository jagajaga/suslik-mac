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

  /// The rework he asked for is the server's (ui-truth 2.18). This device's own note that he asked counts only with an
  /// older server, which says nothing about it.
  @Test func theReworkIsTheServers() throws {
    typealias W = UpdatesInfo.Local.Waiting
    let at = Date(timeIntervalSince1970: 1_796_000_000)
    let asked = W(release: "v1.4.0", patch: "01-a", rework: .init(state: .asked, at: at), saysRework: true)
    #expect(LocalChangesRows.rework(asked, askedHere: false) == .init(state: .asked, at: at))
    // A newer server that says none: none, whatever this device noted (another device, a new release).
    #expect(LocalChangesRows.rework(W(release: "v1.4.0", patch: "01-a", saysRework: true), askedHere: true) == nil)
    // An older server: this device's note, with no time.
    #expect(LocalChangesRows.rework(W(release: "v1.4.0", patch: "01-a"), askedHere: true) == .init(state: .asked))
    #expect(LocalChangesRows.rework(W(release: "v1.4.0", patch: "01-a"), askedHere: false) == nil)
    #expect(LocalChangesRows.rework(nil, askedHere: true) == nil)

  }

  /// The page never contradicts itself (invented changes): while a rework is asked, the change is being reworked since
  /// a time on this device's clock (not "blocks"); once ready (the server's `reworked`, or an older server's `blocked`
  /// with its rework ready), nothing blocks or conflicts and the update can go ahead. One row per change, as many as
  /// the header counts.
  @Test func thePageAgreesWithItselfWhileReworking() throws {
    typealias W = UpdatesInfo.Local.Waiting
    let at = Date(timeIntervalSince1970: 1_796_000_000), now = at.addingTimeInterval(600)
    func local(_ state: UpdatesInfo.Local.Change.State, _ rework: W.Rework?, says: Bool = true) -> UpdatesInfo.Local {
      .init(changes: [.init(id: "01-a", title: "Change A", reason: "Why A", state: state),
                      .init(id: "02-b", title: "Change B", reason: "Why B", state: .applied),
                      .init(id: "03-c", title: "Change C", reason: "Why C", state: .retired)],
            waiting: .init(release: "v9.1.0", patch: "01-a", detail: "v9.1.0 rewrote what A edits", rework: rework, saysRework: says))
    }
    let cases: [(String, UpdatesInfo.Local, Bool)] = [
      ("none", local(.blocked, nil), false),
      ("asked", local(.blocked, .init(state: .asked, at: at)), false),
      ("ready, the server's reworked", local(.reworked, .init(state: .ready, at: at)), true),
      ("ready, an older reworked-less server", local(.blocked, .init(state: .ready, at: at)), true),
    ]
    for (name, l, ahead) in cases {
      let p = LocalChangesRows.page(l, askedHere: { _ in false }, now: now)
      // One row per change, as many as the header says.
      let counted = Int(p.title.split(separator: " ").first ?? "") ?? -1
      #expect(p.rows.count == l.changes.count && counted == p.rows.count, "\(name): \(p.title), \(p.rows.count) rows")
      #expect(p.goesAhead == ahead, "\(name)")
      let words = ([p.badge?.0, p.waiting, p.waitingDetail] + p.rows.flatMap { [$0.badge, $0.note] }).compactMap { $0 }
      if ahead {
        #expect(!words.contains { $0.contains("Blocks the update") || $0.contains("conflicts") || $0 == "Update waiting" }, "\(name): \(words)")
        #expect(p.rows[0].badge == "Reworked · the update can go ahead" && p.rows[0].tone == .good && !p.rows[0].canAct)
        #expect(p.badge?.1 == .good && p.waiting == "Update to v9.1.0 can go ahead: Change A was reworked for it")
      } else {
        #expect(p.badge?.0 == "Update waiting" && p.waiting?.contains("conflicts") == true, "\(name)")
      }
    }
    let asked = LocalChangesRows.page(cases[1].1, askedHere: { _ in false }, now: now).rows[0]
    #expect(asked.badge == "Being reworked since \(When.since(at, now: now))" && !asked.canAct && asked.note != nil)
    #expect(LocalChangesRows.page(cases[0].1, askedHere: { _ in false }).rows[0].canAct, "nothing asked: the two ways out")
    // An older server: this device's note that he asked, with no time.
    let older = LocalChangesRows.page(local(.blocked, nil, says: false), askedHere: { $0 == "01-a" }).rows[0]
    #expect(older.badge == "Being reworked" && !older.canAct)
  }
}
