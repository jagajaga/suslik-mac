import Foundation
import Testing
@testable import SuslikKit
@testable import SuslikUI

/// An action he started is said one way (ActionStatus): queued, running since a local time, then done with its result
/// or failed with a plain reason. Never done without a result ("done · started"), never a state word shown as it came,
/// and no screen says "started." or "restarted" before it knows. (CONTRIBUTING.md "UI truth".)
@Suite struct ActionStatusGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let t0 = Date(timeIntervalSince1970: 1_796_000_000)

  /// Every state the server may send (and some it must not), with every kind of message: done always carries its
  /// result, and no unknown word reaches the line.
  @Test func neverDoneWithoutAResultNorAStateAsItCame() {
    let states = ["queued", "running", "done", "ok", "failed", "error", "started", "launched", "pending", "weird_state", ""]
    let words: [String?] = [nil, "", "started", "Started.", "ok", "12 new days", "nothing new"]
    for st in states {
      for result in words {
        for reason in [nil, "", "The phone's backup is older than a week."] as [String?] {
          let a = ActionStatus(state: st, at: Self.t0, result: result, reason: reason)
          Self.check(a, raw: st)
        }
      }
    }
    for st in MemorySource.Request.State.allCases {
      for m in ["", "started", "Started.", "12 new days"] {
        for run in [nil, MemorySource.Run(at: Self.t0.addingTimeInterval(60), ok: true, message: ""),
                    MemorySource.Run(at: Self.t0.addingTimeInterval(60), ok: false, message: "", reason: "Google said no."),
                    MemorySource.Run(at: Self.t0.addingTimeInterval(-3600), ok: true), MemorySource.Run(at: nil, running: true)] {
          let r = MemorySource.Request(id: "r", state: st, message: m, at: Self.t0).outcome(run: run, now: Self.t0.addingTimeInterval(120))
          Self.check(ActionStatus(r), raw: st.rawValue)
        }
      }
    }
  }

  static func check(_ a: ActionStatus, raw: String) {
    let text = a.text(now: t0.addingTimeInterval(120))
    if case .done(_, let result) = a {
      #expect(MemorySource.Request.isResultText(result), "done with no result: \(text)")
      #expect(text.contains(result))
    }
    #expect(!text.lowercased().contains("started") || text.contains("not started"), "says started: \(text)")
    if !["queued", "running", "done", "failed", "ok", "error", ""].contains(raw) {
      #expect(!text.contains(raw), "the state word \(raw) is shown: \(text)")
    }
    #expect(!text.isEmpty && !a.badge.text.isEmpty)
  }

  /// An older server's "done · started": still running until the job's run after it ends, then that run's outcome;
  /// a queue that never starts is said to be stuck.
  @Test func anOlderServersStartedIsFollowedToItsOutcome() {
    let asked = MemorySource.Request(id: "r", state: .done, message: "started", at: Self.t0)
    #expect(asked.active)
    #expect(ActionStatus(asked.outcome(run: nil, now: Self.t0.addingTimeInterval(60))) == .running(since: Self.t0))
    let ok = asked.outcome(run: .init(at: Self.t0.addingTimeInterval(90), ok: true, message: "3 new days"))
    #expect(ActionStatus(ok) == .done(at: Self.t0, result: "3 new days") && !ok.active)
    let failed = asked.outcome(run: .init(at: Self.t0.addingTimeInterval(90), ok: false, message: "", reason: "The token expired."))
    #expect(ActionStatus(failed) == .failed(at: Self.t0, reason: "The token expired."))
    // An older run tells nothing about this one.
    #expect(ActionStatus(asked.outcome(run: .init(at: Self.t0.addingTimeInterval(-600), ok: true), now: Self.t0.addingTimeInterval(60))).settled == false)
    // Half an hour on with nothing to tell: over, its result not known (said so, not "done").
    let late = asked.outcome(run: nil, now: Self.t0.addingTimeInterval(3600))
    #expect(ActionStatus(late) == .done(at: Self.t0, result: MemorySource.Request.noCount))
    // A newer server's result and reason.
    #expect(ActionStatus(MemorySource.Request(id: "r", state: .done, at: Self.t0, result: "nothing new")) == .done(at: Self.t0, result: "nothing new"))
    let stuck = ActionStatus.queued(since: Self.t0).text(now: Self.t0.addingTimeInterval(11 * 60))
    #expect(stuck.hasPrefix("Still queued after 11 minutes"))
  }

  /// A newer server's done always carries `result {count, unit}`: count 0 is "nothing new", count null is done with its
  /// time alone (not counted), never "nothing new" and never left running.
  @Test func aResultCountOfNullIsDoneNotNothingNew() throws {
    func done(_ result: String) throws -> MemorySource.Request {
      try #require(try MemorySource.parse(Data(#"{"id":"garmin","label":"Garmin","actions":{"feed-now":{"id":"r","state":"done","message":"","at":1796000000,"result":\#(result)}}}"#.utf8)).actions[.feedNow])
    }
    let zero = try done(#"{"count":0,"unit":"day"}"#), null = try done(#"{"count":null,"unit":"day"}"#), some = try done(#"{"count":3,"unit":"day"}"#)
    #expect(ActionStatus(zero) == .done(at: Self.t0, result: "nothing new"))
    #expect(ActionStatus(some) == .done(at: Self.t0, result: "added 3 days"))
    let trips = try done(#"{"count":2,"unit":"trip"}"#)
    #expect(ActionStatus(trips) == .done(at: Self.t0, result: "added 2 trips"))
    #expect(ActionStatus(null) == .done(at: Self.t0, result: "") && !null.active)
    let t = Dates.short(Self.t0.timeIntervalSince1970)
    #expect(ActionStatus(null).text() == "Done \(t)" && ActionStatus(null).badge.text == "Done")
    #expect(!ActionStatus(null).text().contains("nothing new"))
  }

  /// The one line, exactly as every app says it (Android's ActionStatus.line): one space after the word, " · " before
  /// what it did; never two words drawn side by side ("Done  7:52 AM").
  @Test func theLineIsTheSameEverywhere() {
    let t = Dates.short(Self.t0.timeIntervalSince1970)
    #expect(ActionStatus.done(at: Self.t0, result: "").text() == "Done \(t)")
    #expect(ActionStatus.done(at: Self.t0, result: "nothing new").text() == "Done \(t) · nothing new")
    #expect(ActionStatus.done(at: Self.t0, result: "added 3 days").text() == "Done \(t) · added 3 days")
    #expect(ActionStatus.failed(at: Self.t0, reason: "the token expired").text() == "Failed \(t): the token expired")
    #expect(ActionStatus.running(since: Self.t0).text() == "Running since \(t)")
    #expect(ActionStatus.queued(since: nil).text() == "Queued, starts within a minute")
    for a in [ActionStatus.done(at: Self.t0, result: "x"), .failed(at: Self.t0, reason: "y"), .running(since: Self.t0), .queued(since: nil)] {
      #expect(!a.text().contains("  "), "two spaces: \(a.text())")
    }
  }

  /// A source whose job is running is followed (its sheet reads it again) even with no request of his.
  @Test func aRunningJobKeepsTheSheetFollowing() throws {
    var s = try MemorySource.parse(Data(#"{"id":"telegram","label":"Telegram","kind":"graph","status":"ok","memory":{"on":true,"lastRun":{"at":1796000000,"ok":true}}}"#.utf8))
    #expect(!s.busy)
    s.memory?.lastRun = .init(at: nil, running: true)
    #expect(s.busy)
  }

  /// No screen says it started, restarted or sent before it knows: those words come from ActionStatus only.
  @Test func noScreenClaimsItBeforeItKnows() throws {
    let banned = [": started.", "started.\")", "= String(localized: \"Restarted\")", "nothing was lost", "Diagnostics sent"]
    var found: [String] = []
    for dir in ["Sources/Suslik", "Sources/SuslikUI", "Sources/SuslikKit", "iOS/App"] {
      let files = FileManager.default.enumerator(at: Self.root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
      for f in files {
        for (n, line) in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
          let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
          for b in banned where code.contains(b) { found.append("\(f.lastPathComponent):\(n + 1): \(b)") }
        }
      }
    }
    #expect(found.isEmpty, "Say it with ActionStatus once it is known:\n\(found.joined(separator: "\n"))")
  }
}

extension MemorySource.Request.State: CaseIterable {
  public static var allCases: [Self] { [.queued, .running, .done, .failed] }
}
