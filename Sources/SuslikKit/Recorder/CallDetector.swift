import Foundation

/// Tells a call from everything else that uses the microphone, from what Core Audio says about each process: which
/// ones hold the microphone and which play sound. A call is a call app or a browser that holds the microphone for
/// `confirmAfter` seconds without a break while it plays sound; it ends once the microphone has been free for
/// `endAfter` seconds (a switch to AirPods is shorter and is bridged), or for `mutedFor` while the app still plays the
/// others (an app that lets the microphone go while he is muted; the call goes on). A browser plays other tabs too (a
/// video after the call), so it gets `browserMutedFor`: a longer mute there splits the call, a video after it is
/// recorded for that long at most.
///
/// The first seconds are not lost: the recording starts (`begin`) as soon as an app holds the microphone and plays,
/// and is thrown away (`discard`) when the app lets the microphone go before `confirmAfter`, as a voice message does.
/// Suslik itself never counts (the caller leaves its own process out).
public struct CallDetector: Sendable {
  public static let confirmAfter: TimeInterval = 10
  public static let endAfter: TimeInterval = 5
  public static let mutedFor: TimeInterval = 600
  public static let browserMutedFor: TimeInterval = 60

  /// What one app (by the name CallApps gives it) does now: holds the microphone, plays sound.
  public struct Activity: Sendable, Equatable {
    public var app: String
    public var microphone: Bool
    public var playing: Bool
    /// A browser (its other tabs may play too), not a call app.
    public var browser: Bool
    public init(app: String, microphone: Bool, playing: Bool, browser: Bool = false) {
      self.app = app; self.microphone = microphone; self.playing = playing; self.browser = browser
    }
  }

  public enum Event: Sendable, Equatable {
    /// An app holds the microphone and plays: start a provisional recording.
    case begin(String)
    /// It held it long enough: it is a call; keep the recording.
    case confirm(String)
    /// It let go too soon: not a call; delete the provisional recording, never upload it.
    case discard(String)
    /// The call is over.
    case end(String)
  }

  public enum State: Sendable, Equatable {
    case idle
    case provisional(app: String, since: Date)
    case call(app: String, since: Date, freeSince: Date?)
    /// He pressed Stop: nothing more of this call until it ends.
    case declined(app: String, freeSince: Date?)
  }

  public private(set) var state: State = .idle
  /// Apps never to record ("Never record calls in <app>").
  public var excluded: Set<String>
  private var last: [Activity] = []

  public init(excluded: Set<String> = []) { self.excluded = excluded }

  /// Each process Core Audio lists, as each app's activity: processes of one app (Chrome's helpers, FaceTime's
  /// daemons) count together; processes that are no call app or browser are left out. The dedicated call apps first.
  public static func activity(_ processes: [CallApps.Process]) -> [Activity] {
    var out: [Activity] = []
    let ordered = processes.sorted { (CallApps.dedicatedName($0.bundleID) == nil ? 1 : 0) < (CallApps.dedicatedName($1.bundleID) == nil ? 1 : 0) }
    for p in ordered {
      guard let name = CallApps.name(p.bundleID) else { continue }
      if let i = out.firstIndex(where: { $0.app == name }) {
        out[i].microphone = out[i].microphone || p.recording
        out[i].playing = out[i].playing || p.playing
      } else {
        out.append(Activity(app: name, microphone: p.recording, playing: p.playing, browser: CallApps.dedicatedName(p.bundleID) == nil))
      }
    }
    return out
  }

  /// When the state changes by itself (a hold reaches `confirmAfter`, a free microphone reaches `endAfter`): the
  /// caller calls `tick` then. Nil while nothing waits.
  public var nextDeadline: Date? {
    switch state {
    case .idle: nil
    // Silent: no deadline; it is a call once the app plays again (a change Core Audio tells), or never.
    case .provisional(let app, let since): plays(app) ? since.addingTimeInterval(Self.confirmAfter) : nil
    case .call(let app, _, let free), .declined(let app, let free): free?.addingTimeInterval(gap(app))
    }
  }

  /// What Core Audio says now (each change of it).
  public mutating func update(_ activity: [Activity], now: Date) -> [Event] {
    last = activity.filter { !excluded.contains($0.app) }
    return step(now)
  }

  /// A deadline passed with nothing new from Core Audio.
  public mutating func tick(now: Date) -> [Event] { step(now) }

  /// Stop in the banner: the recording ends now, and this call is not picked up again.
  public mutating func decline() {
    switch state {
    case .provisional(let app, _), .call(let app, _, _): state = .declined(app: app, freeSince: nil)
    default: break
    }
  }

  private func holds(_ app: String) -> Bool { last.contains { $0.app == app && $0.microphone } }
  private func plays(_ app: String) -> Bool { last.contains { $0.app == app && $0.playing } }
  /// How long the microphone may be free before the call is over: longer while the app still plays the others.
  private func gap(_ app: String) -> TimeInterval {
    guard let a = last.first(where: { $0.app == app && $0.playing }) else { return Self.endAfter }
    return a.browser ? Self.browserMutedFor : Self.mutedFor
  }

  private mutating func step(_ now: Date) -> [Event] {
    var events: [Event] = []
    switch state {
    case .idle:
      break
    case .provisional(let app, let since):
      if !holds(app) {
        state = .idle
        events.append(.discard(app))
      } else if plays(app), now.timeIntervalSince(since) >= Self.confirmAfter {
        state = .call(app: app, since: since, freeSince: nil)
        events.append(.confirm(app))
      }
    case .call(let app, let since, let free):
      if holds(app) {
        state = .call(app: app, since: since, freeSince: nil)
      } else if let free, now.timeIntervalSince(free) >= gap(app) {
        state = .idle
        events.append(.end(app))
      } else {
        state = .call(app: app, since: since, freeSince: free ?? now)
      }
    case .declined(let app, let free):
      if holds(app) {
        state = .declined(app: app, freeSince: nil)
      } else if let free, now.timeIntervalSince(free) >= gap(app) {
        state = .idle
        events.append(.end(app))
      } else {
        state = .declined(app: app, freeSince: free ?? now)
      }
    }
    if state == .idle, let a = last.first(where: { $0.microphone && $0.playing }) {
      state = .provisional(app: a.app, since: now)
      events.append(.begin(a.app))
    }
    return events
  }
}
