import SwiftUI
import SuslikKit

/// One action he started (Feed Now, Back Up Now, Run Now, Restart, Send…), said the same way everywhere: queued, then
/// running since a local time, then done with its result ("12 new", "nothing new") or failed with a plain reason.
/// Never "done" before the result is known, never "started" as a result, never a state word shown as it came.
/// (CONTRIBUTING.md "UI truth"; ActionStatusGuardTests.)
public enum ActionStatus: Equatable, Sendable {
  case queued(since: Date?)
  case running(since: Date?)
  case done(at: Date?, result: String)
  case failed(at: Date?, reason: String)

  /// After this long in the queue it is said to be stuck, with what to do.
  public static let stuckAfter: TimeInterval = 5 * 60

  /// A source's request, read with its job's run (MemorySource.outcome).
  public init(_ r: MemorySource.Request) {
    switch r.state {
    case .queued: self = .queued(since: r.at)
    case .running: self = .running(since: r.since ?? r.at)
    case .done:
      // A count first ("added 3 days", "nothing new" with why), then the server's words; "started" is no result. A run
      // that came back with its result object but no count (null) is done, said by its time alone.
      let words = [r.result, r.message].compactMap { $0 }.first { MemorySource.Request.isResultText($0) }
      let counted = r.added.map { n -> String in
        if n == 0 {
          if let why = r.reason { return String(localized: "nothing new: \(PlainText.flow(why))") }
          return words.flatMap { $0 == "nothing new" ? nil : $0 } ?? String(localized: "nothing new")
        }
        return r.unit.map { String(localized: "added \(HealthWords.count(n, $0))") } ?? String(localized: "added \(n)")
      }
      let result = counted ?? words ?? (r.resultSaid ? "" : nil)
      self = result.map { .done(at: r.at, result: PlainText.flow($0)) } ?? .running(since: r.since ?? r.at)
    case .failed: self = .failed(at: r.at, reason: Self.reason(r.reason ?? r.message))
    }
  }

  /// A state word from the server: the four it may send; any other is "waiting for your server", never the word.
  public init(state: String, at: Date?, since: Date? = nil, result: String? = nil, reason: String? = nil) {
    switch state {
    case "queued": self = .queued(since: at)
    case "running": self = .running(since: since ?? at)
    case "done", "ok":
      self = result.flatMap { MemorySource.Request.isResultText($0) ? $0 : nil }.map { .done(at: at, result: PlainText.flow($0)) } ?? .running(since: since ?? at)
    case "failed", "error": self = .failed(at: at, reason: Self.reason(reason))
    default: self = .queued(since: at)
    }
  }

  public static func reason(_ r: String?) -> String {
    // No words, or only "started": no reason given.
    guard MemorySource.Request.isResultText(r), let r else { return String(localized: "your server didn't say why") }
    return PlainText.flow(r)
  }

  /// It is over (done or failed): nothing more to wait for.
  public var settled: Bool {
    switch self {
    case .done, .failed: true
    case .queued, .running: false
    }
  }

  public var badge: (text: String, tone: SecretsBadge.Tone) {
    switch self {
    case .queued: (String(localized: "Queued"), .off)
    case .running: (String(localized: "Running"), .busy)
    case .done: (String(localized: "Done"), .good)
    case .failed: (String(localized: "Failed"), .bad)
    }
  }

  /// The one line, the same words in every app (Android's ActionStatus.line): "Queued, starts within a minute",
  /// "Running since 7:50 AM", "Done 7:52 AM", "Done 7:52 AM · nothing new", "Done 7:52 AM · added 3 days",
  /// "Failed 7:52 AM: the token expired". Times are this device's own (Dates.short), one space after the word.
  public func text(now: Date = Date()) -> String {
    let at = { (d: Date?) in d.map { " " + Dates.short($0.timeIntervalSince1970) } ?? "" }
    switch self {
    case .queued(let since):
      if let since, now.timeIntervalSince(since) > Self.stuckAfter {
        return String(localized: "Still queued after \(Int(now.timeIntervalSince(since) / 60)) minutes: your server has not started it. Try again later.")
      }
      return String(localized: "Queued, starts within a minute")
    case .running(let since):
      return since.map { String(localized: "Running since \(Dates.short($0.timeIntervalSince1970))") } ?? String(localized: "Running now")
    case .done(let when, let result):
      return String(localized: "Done\(at(when))") + (result.isEmpty ? "" : " · " + result)
    case .failed(let when, let reason):
      return String(localized: "Failed\(at(when)): \(reason)")
    }
  }

}

/// The badge and its line, as a source's sheet, a module's page and Settings draw them.
public struct ActionStatusLine: View {
  public let status: ActionStatus
  public let probe: String

  /// Its state's mark, then the one line (ActionStatus.text): "Done 7:52 AM · nothing new".
  public var body: some View {
    SecretsBadge(text: status.text(), tone: status.badge.tone, probe: probe, wraps: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  public init(_ status: ActionStatus, probe: String) { self.status = status; self.probe = probe }
}

extension ActionStatus {
  var isFailure: Bool { if case .failed = self { true } else { false } }
}
