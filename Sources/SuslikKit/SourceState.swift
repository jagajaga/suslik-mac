import Foundation

// feature: memory.sources
/// A source's memory state (MemorySource.FeedState: GET /api/v1/memory/sources `state`, else its one fallback), as
/// every screen reads it: on, feed, count and unit, freshness, schedule. (CONTRIBUTING.md "UI truth";
/// OneSourceGuardTests.)
public typealias SourceState = MemorySource.FeedState

public extension MemorySource.FeedState {
  /// A schedule as data: every so many seconds, or its run times over the coming day (`state.schedule`, a backup's
  /// `plan`).
  enum Schedule: Equatable, Sendable, Codable {
    case every(TimeInterval)
    case daily([Date])
  }

  /// Its schedule, when the server says one.
  var schedule: Schedule? {
    if let every, every > 0 { return .every(every) }
    return daily.isEmpty ? nil : .daily(daily)
  }

  /// It needs a look: behind or failed, and not switched off (the badge, the list's summary, the pulse).
  var needsLook: Bool { (feed == .behind || feed == .failed) && on != false }

  /// `{every: seconds}` or `{daily: [epochs]}`; nil otherwise.
  internal static func schedule(_ j: J) -> Schedule? {
    if let every = j["every"].double, every > 0 { return .every(every) }
    guard j["daily"].exists else { return nil }
    return .daily(j["daily"].array.compactMap { $0.double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } })
  }
}

public extension MemorySource {
  /// Its memory state (FeedState), the one every screen reads.
  var state: SourceState { feedState }
}
