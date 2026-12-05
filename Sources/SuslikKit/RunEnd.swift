import Foundation

/// How a run ended (docs/API.md "Action outcomes", RunEnd): a module's `runs[].lastRun` and a connector's `lastRun`.
/// done: it did its work (with how much, when it said); partial: only part of it, and why; skipped: nothing this time,
/// on purpose, and why; failed: why.
public struct RunEnd: Hashable, Sendable {
  public enum State: String, Sendable { case done, partial, skipped, failed }

  /// What it did: `count` of `unit` ("12 message"); `count` nil when it did not say how many.
  public struct Result: Hashable, Sendable {
    public var count: Int?
    public var unit: String
    public init(count: Int?, unit: String) { self.count = count; self.unit = unit }
  }

  public var state: State
  /// partial, skipped, failed: why, in the server's plain words (lines joined: PlainText.flow); nil when it did not say.
  public var reason: String?
  /// done, partial: what it did, when it said.
  public var result: Result?

  public init(state: State, reason: String? = nil, result: Result? = nil) {
    self.state = state; self.reason = reason; self.result = result
  }

  /// The one fallback: a newer server's `state`; an older server sends none (nor a word this app knows), and its `ok`
  /// is done or failed as before. [reason] is the older server's why when it has no `reason` field.
  init(_ j: J, ok: Bool, reason older: String? = nil) {
    state = State(rawValue: j["state"].str ?? "") ?? (ok ? .done : .failed)
    let why = (j["reason"].str ?? (j["state"].exists ? nil : older)).map(PlainText.flow)
    reason = state == .done ? nil : why
    let r = j["result"]
    result = state == .done || state == .partial ? r["unit"].str.map { Result(count: r["count"].int, unit: $0) } : nil
  }

  /// As a newer server sends it (the demo's answers).
  public var json: [String: Any] {
    ["state": state.rawValue, "reason": reason ?? NSNull(),
     "result": result.map { ["count": $0.count ?? NSNull(), "unit": $0.unit] as [String: Any] } ?? NSNull()]
  }
}
