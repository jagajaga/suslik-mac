import Foundation

/// Tells a call from everything else that uses the microphone, from what Core Audio says about each process (which
/// ones hold the microphone, which have an output open) and from what the recording hears of the app itself.
///
/// The first seconds are not lost: a provisional recording starts (`begin`) as soon as a call app or a browser holds
/// the microphone with its output open. An open output is no proof of a call: Slack and Discord keep a silent one open
/// all day, also while he records a voice message. So the recording is kept (`confirm`) only once:
///
/// - the app was heard for `heardAfter` seconds within `heardWithin` (sound above silence, counted while it held the
///   microphone; a chime is shorter, and chimes hours apart do not add up) and `confirmAfter` seconds have passed since
///   it began. Quiet at first is fine: the recording waits, for as long as the microphone is held, and then has the call
///   from its first second, or its last `leadIn` before the others were heard: what he said alone in a voice channel
///   for hours is not the call that came then;
/// - or nobody could be heard whatever happened (`Evidence.deaf`: System Audio Recording is not allowed, not asked for
///   yet, or the tap does not run): silence proves nothing then, so the old sign counts, the microphone held with the
///   output open, for `deafConfirmAfter` seconds without a break. A call is recorded with his microphone only. The
///   price: a voice message longer than that, in an app with a silent output open, on a Mac without the permission,
///   still counts as a call; nothing on that Mac tells the two apart.
///
/// The rule for a hold that stays silent to its end: with the permission, it is not a call and is deleted
/// (`discard`) once the microphone has been free for `endAfter` seconds, however long it was. In a call somebody says
/// something, or it rings; a voice message, a dictation or an empty voice channel is what stays silent.
///
/// Several apps may hold the microphone at once (Discord idle in a channel, and a Zoom call): each has its own
/// provisional recording until one of them proves to be the call; the others' are then deleted.
///
/// A call ends once the microphone has been free for `endAfter` seconds (a switch to AirPods is shorter and is
/// bridged), or for `mutedFor` while the app still plays the others (an app that lets the microphone go while he is
/// muted; the call goes on). A browser plays other tabs too (a video after the call), so it gets `browserMutedFor`: a
/// longer mute there splits the call, a video after it is recorded for that long at most.
/// Suslik itself never counts (the caller leaves its own process out).
public struct CallDetector: Sendable {
  public static let confirmAfter: TimeInterval = 10
  /// Seconds of the others' sound that make it a call: longer than a start sound or a notification.
  public static let heardAfter: TimeInterval = 3
  public static let heardWithin: TimeInterval = 60
  /// Seconds kept from before the others were first heard.
  public static let leadIn: TimeInterval = 1800
  public static let deafConfirmAfter: TimeInterval = 30
  public static let endAfter: TimeInterval = 5
  public static let mutedFor: TimeInterval = 600
  public static let browserMutedFor: TimeInterval = 60

  /// What an app's provisional recording can tell about the others in it.
  public enum Evidence: Sendable, Equatable {
    /// It hears the app: seconds of sound so far. Silence means silence.
    case listening(heard: TimeInterval)
    /// It may be unable to hear the app (seconds of sound so far, if any): silence means nothing.
    case deaf(heard: TimeInterval)
    /// Nothing is recorded (automatic recording is off, or he is signed out): the banner may only offer to. Being
    /// wrong costs a banner, so the microphone held for `confirmAfter` with the output open is enough.
    case notRecording

    var heard: TimeInterval {
      switch self {
      case .listening(let s), .deaf(let s): s
      case .notRecording: 0
      }
    }
  }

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
    /// It is a call: keep the recording.
    case confirm(String)
    /// It is not a call: delete the provisional recording, never upload it.
    case discard(String)
    /// The call is over.
    case end(String)
  }

  /// An app that holds the microphone and may be in a call.
  public struct Candidate: Sendable, Equatable {
    public var app: String
    public var since: Date
    /// Since when it has held the microphone without a break.
    var heldSince: Date
    /// When it let the microphone go (nil: it holds it).
    var freeSince: Date?
    /// What was heard of it lately while it held the microphone (what plays between two voice messages does not count).
    var sounds: [Sound] = []
    var heard: TimeInterval { sounds.reduce(0) { $0 + $1.seconds } }
    var evidence: Evidence = .notRecording

    init(app: String, since: Date) { self.app = app; self.since = since; heldSince = since }
  }

  struct Sound: Sendable, Equatable { var at: Date; var seconds: TimeInterval }

  public enum State: Sendable, Equatable {
    case idle
    case provisional([Candidate])
    case call(app: String, since: Date, freeSince: Date?)
  }

  /// Apps whose call he stopped: nothing more of it until it ends (when each let the microphone go; nil: it holds it).
  /// Another app's call is recorded meanwhile.
  private var declined: [String: Date?] = [:]

  public private(set) var state: State = .idle
  /// Apps never to record ("Never record calls in <app>").
  public private(set) var excluded: Set<String>
  private var all: [Activity] = []
  private var last: [Activity] { all.filter { !excluded.contains($0.app) } }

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

  /// The apps that may be in a call (each with a provisional recording of its own).
  public var candidates: [String] { if case .provisional(let c) = state { c.map(\.app) } else { [] } }

  /// When the state changes by itself (a hold reaches `confirmAfter`, a free microphone reaches `endAfter`): the
  /// caller calls `tick` then. Nil while nothing waits; a silent hold waits for sound, which the caller tells.
  public var nextDeadline: Date? {
    var all = declined.compactMap { app, free in free?.addingTimeInterval(gap(app)) }
    switch state {
    case .idle: break
    case .provisional(let cs): all += cs.compactMap(deadline)
    case .call(let app, _, let free): if let free { all.append(free.addingTimeInterval(gap(app))) }
    }
    return all.min()
  }

  private func deadline(_ c: Candidate) -> Date? {
    if let free = c.freeSince { return free.addingTimeInterval(Self.endAfter) }
    if c.heard >= Self.heardAfter { return c.since.addingTimeInterval(Self.confirmAfter) }
    guard plays(c.app) else { return nil }
    return switch c.evidence {
    case .listening: nil
    case .deaf: c.heldSince.addingTimeInterval(Self.deafConfirmAfter)
    case .notRecording: c.heldSince.addingTimeInterval(Self.confirmAfter)
    }
  }

  /// What Core Audio says now (each change of it), and what each provisional recording has heard.
  public mutating func update(_ activity: [Activity], evidence: [String: Evidence] = [:], now: Date) -> [Event] {
    // What was heard until now belongs to the hold until now.
    take(evidence, now)
    all = activity
    return step(now)
  }

  /// A deadline passed, or a recording heard something, with nothing new from Core Audio.
  public mutating func tick(evidence: [String: Evidence] = [:], now: Date) -> [Event] {
    take(evidence, now)
    return step(now)
  }

  /// The apps never to record changed: what is recorded of one of them stops now.
  public mutating func exclude(_ apps: Set<String>, now: Date) -> [Event] {
    excluded = apps
    var events: [Event] = []
    switch state {
    case .idle: break
    case .provisional(let cs):
      events = cs.filter { apps.contains($0.app) }.map { .discard($0.app) }
      keep(cs.filter { !apps.contains($0.app) })
    case .call(let app, _, _):
      if apps.contains(app) { state = .idle; events = [.end(app)] }
    }
    return events + step(now)
  }

  /// Stop in the banner: the recording ends now, and this call is not picked up again.
  public mutating func decline() {
    if case .call(let app, _, _) = state { declined[app] = .some(nil); state = .idle }
  }

  /// Looks at what goes on afresh, as if it had just begun (another account, or one at last known).
  public mutating func restart() { state = .idle }

  private func holds(_ app: String) -> Bool { last.contains { $0.app == app && $0.microphone } }
  private func plays(_ app: String) -> Bool { last.contains { $0.app == app && $0.playing } }
  /// How long the microphone may be free before the call is over: longer while the app still plays the others.
  private func gap(_ app: String) -> TimeInterval {
    guard let a = last.first(where: { $0.app == app && $0.playing }) else { return Self.endAfter }
    return a.browser ? Self.browserMutedFor : Self.mutedFor
  }

  private mutating func keep(_ cs: [Candidate]) { state = cs.isEmpty ? .idle : .provisional(cs) }

  private mutating func take(_ evidence: [String: Evidence], _ now: Date) {
    guard case .provisional(var cs) = state else { return }
    for i in cs.indices {
      let new = evidence[cs[i].app] ?? .notRecording
      let more = new.heard - cs[i].evidence.heard
      if cs[i].freeSince == nil, more > 0 { cs[i].sounds.append(Sound(at: now, seconds: more)) }
      cs[i].sounds.removeAll { now.timeIntervalSince($0.at) > Self.heardWithin }
      cs[i].evidence = new
    }
    state = .provisional(cs)
  }

  private func isCall(_ c: Candidate, _ now: Date) -> Bool {
    guard c.freeSince == nil else { return false }
    if c.heard >= Self.heardAfter { return now.timeIntervalSince(c.since) >= Self.confirmAfter }
    guard plays(c.app) else { return false }
    return switch c.evidence {
    case .listening: false
    case .deaf: now.timeIntervalSince(c.heldSince) >= Self.deafConfirmAfter
    case .notRecording: now.timeIntervalSince(c.heldSince) >= Self.confirmAfter
    }
  }

  private mutating func step(_ now: Date) -> [Event] {
    var events: [Event] = []
    for (app, free) in declined {
      if holds(app) {
        declined[app] = .some(nil)
      } else if let free, now.timeIntervalSince(free) >= gap(app) {
        declined[app] = nil
      } else {
        declined[app] = .some(free ?? now)
      }
    }
    switch state {
    case .idle:
      break
    case .provisional(var cs):
      for i in cs.indices {
        if !holds(cs[i].app) {
          cs[i].freeSince = cs[i].freeSince ?? now
        } else if cs[i].freeSince != nil {
          cs[i].freeSince = nil
          cs[i].heldSince = now
        }
      }
      if let call = cs.first(where: { isCall($0, now) }) {
        events += cs.filter { $0.app != call.app }.map { .discard($0.app) }
        events.append(.confirm(call.app))
        state = .call(app: call.app, since: call.since, freeSince: nil)
      } else {
        let gone = cs.filter { c in c.freeSince.map { now.timeIntervalSince($0) >= Self.endAfter } ?? false }
        events += gone.map { .discard($0.app) }
        keep(cs.filter { c in !gone.contains { $0.app == c.app } })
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
    }
    var cs: [Candidate]
    switch state {
    case .idle: cs = []
    case .provisional(let c): cs = c
    default: return events
    }
    for a in last where a.microphone && a.playing && declined[a.app] == nil && !cs.contains(where: { $0.app == a.app }) {
      cs.append(Candidate(app: a.app, since: now))
      events.append(.begin(a.app))
    }
    keep(cs)
    return events
  }
}

/// How much of a side's sound is above silence. A tenth of a second counts when its loudest sample does: speech and
/// music do, digital silence, dither and the faint noise an idle stream carries do not.
public struct AudibleMeter: Sendable {
  /// About -50 dB of full scale.
  public static let floor: Float = 0.003
  static let window = Int(StereoMixer.rate / 10)
  /// Seconds above silence so far.
  public private(set) var seconds: TimeInterval = 0
  private var windows = 0
  private var count = 0
  private var peak: Float = 0

  public init() {}

  /// 48 kHz mono samples, as they come.
  public mutating func add(_ samples: [Float]) {
    for s in samples {
      peak = max(peak, abs(s))
      count += 1
      if count == Self.window {
        if peak > Self.floor { windows += 1 }
        count = 0
        peak = 0
      }
    }
    seconds = Double(windows) / 10
  }
}
