import Foundation

/// Which processes' sound is "the call". Core Audio lists every process that has audio (with its bundle id and
/// whether it is playing now); the call apps' processes that play are tapped, so music elsewhere mostly stays out. A
/// browser counts (Meet, Teams and Zoom on the web). Every call app or browser playing is tapped together: hearing a
/// YouTube tab next to the call is better than missing the call because Slack or Discord holds a silent stream open.
/// Nothing of theirs playing → the whole system output (minus Suslik itself), never nothing.
public enum CallApps {
  /// Bundle id prefixes → the name the panel shows. Matched by prefix and case-insensitively: helpers and renderers
  /// play the sound ("com.google.Chrome.helper", "company.thebrowser.browser.helper").
  public static let dedicated: [(prefix: String, name: String)] = [
    ("us.zoom.", "Zoom"),
    ("com.microsoft.teams", "Microsoft Teams"),
    ("ru.keepcoder.Telegram", "Telegram"),
    ("org.telegram.", "Telegram"),
    ("com.tdesktop.Telegram", "Telegram"),
    ("com.apple.FaceTime", "FaceTime"),
    ("com.apple.avconferenced", "FaceTime"),  // FaceTime's calls play from this daemon
    ("com.apple.telephonyutilities.callservicesd", "FaceTime"),  // an iPhone's call taken on the Mac
    ("com.tinyspeck.slackmacgap", "Slack"),
    ("com.hnc.Discord", "Discord"),
    ("net.whatsapp.WhatsApp", "WhatsApp"),
    ("desktop.WhatsApp", "WhatsApp"),
    ("com.cisco.webexmeetingsapp", "Webex"),
    ("Cisco-Systems.Spark", "Webex"),
    ("com.skype.skype", "Skype"),
    ("com.ringcentral.", "RingCentral"),
    ("com.google.meet", "Google Meet"),
  ]

  public static let browsers: [(prefix: String, name: String)] = [
    ("com.google.Chrome", "Chrome"),  // also Beta, Canary, its helpers and installed web apps (Meet as an app)
    ("org.chromium.", "Chromium"),
    ("com.apple.SafariTechnologyPreview", "Safari Technology Preview"),
    ("com.apple.Safari", "Safari"),
    ("com.apple.WebKit.GPU", "Safari"),  // Safari's (and Orion's) pages play from WebKit's GPU process
    ("com.apple.WebKit.WebContent", "Safari"),
    ("org.mozilla.", "Firefox"),  // Firefox, Developer Edition, Nightly and its plugin-container media processes
    ("company.thebrowser.Browser", "Arc"),
    ("company.thebrowser.dia", "Dia"),
    ("ai.perplexity.comet", "Comet"),
    ("com.microsoft.edgemac", "Edge"),
    ("com.brave.Browser", "Brave"),
    ("com.operasoftware.Opera", "Opera"),
    ("com.vivaldi.Vivaldi", "Vivaldi"),
    ("com.kagi.kagimacOS", "Orion"),
    ("app.zen-browser.zen", "Zen"),
    ("net.waterfox.", "Waterfox"),
    ("io.gitlab.librewolf", "LibreWolf"),
    ("ru.yandex.desktop.yandex-browser", "Yandex Browser"),
  ]

  public struct Process: Sendable, Equatable {
    public var id: UInt32
    public var bundleID: String
    public var playing: Bool
    /// The Unix process (0 when not known).
    public var pid: Int32
    /// It holds the microphone now (Core Audio's IsRunningInput): the call recorder's sign of a call.
    public var recording: Bool
    public init(id: UInt32, bundleID: String, playing: Bool, pid: Int32 = 0, recording: Bool = false) {
      self.id = id; self.bundleID = bundleID; self.playing = playing; self.pid = pid; self.recording = recording
    }
  }

  public struct Pick: Sendable, Equatable {
    /// Core Audio process objects to tap; empty = the whole system output.
    public var ids: [UInt32]
    /// "Zoom", "Chrome", "Zoom, Chrome"; nil = the whole system output.
    public var name: String?
    public init(ids: [UInt32], name: String?) { self.ids = ids; self.name = name }
    public static let everything = Pick(ids: [], name: nil)
  }

  /// The bundle id an audio process counts as. WebKit plays and records for whoever shows the page: Safari, but also any
  /// app with a web view (a call app built on one, a mail window). Such a helper is its host app's, when the system says
  /// which that is, never "Safari" by itself.
  public static func owner(_ bundleID: String, host: String?) -> String {
    guard isWebKitHelper(bundleID), let host, !host.isEmpty else { return bundleID }
    return host
  }

  public static func isWebKitHelper(_ bundleID: String) -> Bool { bundleID.lowercased().hasPrefix("com.apple.webkit.") }

  /// The processes of one app (by its name here) to tap while it is not yet known whether it is in a call: its own
  /// sound only, so nothing else that plays (a song, another tab's video in another browser) counts as the others.
  /// Nil: the app has no process to tap. Those playing, else all of them.
  public static func pick(_ processes: [Process], of app: String) -> Pick? {
    let own = processes.filter { name($0.bundleID) == app }
    let playing = own.filter(\.playing)
    let ids = (playing.isEmpty ? own : playing).map(\.id).sorted()
    return ids.isEmpty ? nil : Pick(ids: ids, name: app)
  }

  /// What to tap next of that app, or nil to keep the running tap: a process of it that started playing is added, a
  /// stalled tap is made again; never the whole output.
  public static func next(current: Pick, processes: [Process], of app: String, hearing: Hearing) -> Pick? {
    guard let desired = pick(processes, of: app) else { return nil }
    let news = processes.contains { $0.playing && desired.ids.contains($0.id) && !current.ids.contains($0.id) }
    guard hearing.stalled || news else { return nil }
    return merge(desired, keeping: current, processes)
  }

  public static func name(_ bundleID: String) -> String? {
    let b = bundleID.lowercased()
    return (dedicated + browsers).first { b.hasPrefix($0.prefix.lowercased()) }?.name
  }

  /// The processes to tap: every call app and browser playing now (dedicated apps named first); else the whole
  /// system output. An app open but silent is not tapped: the whole output hears it once it plays, and `next` then
  /// narrows to it.
  public static func pick(_ processes: [Process]) -> Pick {
    let hits = processes.filter { $0.playing && name($0.bundleID) != nil }
    guard !hits.isEmpty else { return .everything }
    var names: [String] = []
    let order = hits.sorted { (dedicatedName($0.bundleID) == nil ? 1 : 0, $0.id) < (dedicatedName($1.bundleID) == nil ? 1 : 0, $1.id) }
    for p in order { if let n = name(p.bundleID), !names.contains(n) { names.append(n) } }
    return Pick(ids: hits.map(\.id).sorted(), name: names.joined(separator: ", "))
  }

  static func dedicatedName(_ bundleID: String) -> String? {
    let b = bundleID.lowercased()
    return dedicated.first { b.hasPrefix($0.prefix.lowercased()) }?.name
  }

  /// What the running tap sees, every few seconds.
  public struct Hearing: Sendable, Equatable {
    /// No buffers for a few seconds: the output device changed (headphones, AirPods) and the tap's device stopped.
    public var stalled: Bool
    /// Seconds since the tap last carried sound above silence (since it started, if never).
    public var quietFor: Double
    public init(stalled: Bool, quietFor: Double) { self.stalled = stalled; self.quietFor = quietFor }
  }

  /// Seconds of silence on an app's tap, while something on the Mac plays, before the whole output is tapped instead.
  public static let widenAfter: Double = 12

  /// What to tap next, or nil to keep the tap that runs. `current` is what is tapped now. Never leaves the call
  /// unheard: a stalled tap is made again; an app's tap that stays silent while sound plays widens to the whole output
  /// (its sound may come from a process not on the lists, or a new helper); a call app that starts playing later (the
  /// Meet tab opened after Live) is added. Once widened for silence it stays wide for the call.
  public static func next(current: Pick, widened: Bool, processes: [Process], hearing: Hearing) -> Pick? {
    let desired = widened ? .everything : pick(processes)
    if hearing.stalled { return current.ids.isEmpty || widened ? .everything : merge(desired, keeping: current, processes) }
    if widened || !current.ids.isEmpty && hearing.quietFor >= widenAfter && processes.contains(where: \.playing) {
      return current.ids.isEmpty ? nil : .everything
    }
    guard !desired.ids.isEmpty, !Set(desired.ids).isSubset(of: Set(current.ids)) else { return nil }
    return merge(desired, keeping: current, processes)
  }

  /// `desired` plus the tapped processes still listed (an app that paused keeps its place, so taps do not flap).
  static func merge(_ desired: Pick, keeping current: Pick, _ processes: [Process]) -> Pick {
    guard !desired.ids.isEmpty else { return desired }
    let alive = Set(processes.map(\.id))
    let kept = current.ids.filter { alive.contains($0) && !desired.ids.contains($0) }
    guard !kept.isEmpty else { return desired }
    let all = processes.filter { desired.ids.contains($0.id) || kept.contains($0.id) }.map { Process(id: $0.id, bundleID: $0.bundleID, playing: true, pid: $0.pid) }
    return pick(all)
  }

  /// The sample rate the tap's frames really arrive at, when it is not the one its format says (nil when it is, or
  /// when too little was measured). The aggregate's format is read once when the tap starts; the output device can
  /// change its rate underneath (the microphone's voice processing starting after it, AirPods switching to their
  /// headset mode for a call). Speech labelled 48 kHz that is really 24 kHz reaches the recognizer at twice its speed:
  /// the level moves, no words come out (2026-12-01).
  public static func trueRate(frames: Int, seconds: Double, claimed: Double) -> Double? {
    guard seconds >= 2, claimed > 0, frames > 0 else { return nil }
    let measured = Double(frames) / seconds
    guard abs(measured - claimed) / claimed > 0.15 else { return nil }
    let rates: [Double] = [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
    return rates.min { abs($0 - measured) < abs($1 - measured) }
  }

  /// Seconds the whole output's tap stays silent, while sound plays, before the panel asks for System Audio Recording.
  public static let notAllowedAfter: Double = 20

  /// The whole output's tap is silent while sound plays on the Mac: System Audio Recording is most likely not allowed
  /// for Suslik (macOS hands a denied tap zeros, never an error), or everyone in the call is muted.
  public static func probablyNotAllowed(current: Pick, processes: [Process], hearing: Hearing) -> Bool {
    current.ids.isEmpty && !hearing.stalled && hearing.quietFor >= notAllowedAfter && processes.contains(where: \.playing)
  }
}
