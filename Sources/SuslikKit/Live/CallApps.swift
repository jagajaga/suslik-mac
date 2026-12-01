import Foundation

// feature: live.session
/// Which processes' sound is "the call". Core Audio lists every process that has audio (with its bundle id and
/// whether it is playing now); the call app's processes are tapped, so music or a video elsewhere stays out. A
/// browser counts (Meet, Teams and Zoom on the web); a dedicated call app playing sound wins over a browser. Nothing
/// recognized → the whole system output (minus Suslik itself).
public enum CallApps {
  /// Bundle id prefixes → the name the panel shows. Helpers match by prefix ("com.google.Chrome.helper").
  public static let dedicated: [(prefix: String, name: String)] = [
    ("us.zoom.", "Zoom"),
    ("com.microsoft.teams", "Microsoft Teams"),
    ("ru.keepcoder.Telegram", "Telegram"),
    ("org.telegram.", "Telegram"),
    ("com.tdesktop.Telegram", "Telegram"),
    ("com.apple.FaceTime", "FaceTime"),
    ("com.apple.avconferenced", "FaceTime"),  // FaceTime's calls play from this daemon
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
    ("com.google.Chrome", "Chrome"),
    ("com.apple.Safari", "Safari"),
    ("com.apple.WebKit.GPU", "Safari"),  // Safari's pages play from WebKit's GPU process
    ("org.mozilla.firefox", "Firefox"),
    ("company.thebrowser.Browser", "Arc"),
    ("com.microsoft.edgemac", "Edge"),
    ("com.brave.Browser", "Brave"),
    ("com.operasoftware.Opera", "Opera"),
    ("com.vivaldi.Vivaldi", "Vivaldi"),
    ("ru.yandex.desktop.yandex-browser", "Yandex Browser"),
  ]

  static let alwaysRunning: Set<String> = ["com.apple.avconferenced"]

  public struct Process: Sendable, Equatable {
    public var id: UInt32
    public var bundleID: String
    public var playing: Bool
    /// The Unix process (0 when not known).
    public var pid: Int32
    public init(id: UInt32, bundleID: String, playing: Bool, pid: Int32 = 0) { self.id = id; self.bundleID = bundleID; self.playing = playing; self.pid = pid }
  }

  public struct Pick: Sendable, Equatable {
    /// Core Audio process objects to tap; empty = the whole system output.
    public var ids: [UInt32]
    /// "Zoom", "Chrome", "Zoom, Chrome"; nil = the whole system output.
    public var name: String?
  }

  static func name(_ bundleID: String, in list: [(prefix: String, name: String)]) -> String? {
    list.first { bundleID.hasPrefix($0.prefix) }?.name
  }

  /// The processes to tap: dedicated call apps playing now; else browsers playing now; else dedicated call apps that
  /// are open (a call that has not made a sound yet); else nothing (the whole system output).
  public static func pick(_ processes: [Process]) -> Pick {
    func take(_ list: [(prefix: String, name: String)], playingOnly: Bool) -> Pick? {
      let hits = processes.filter { (!playingOnly || $0.playing) && name($0.bundleID, in: list) != nil }
      guard !hits.isEmpty else { return nil }
      var names: [String] = []
      for p in hits { if let n = name(p.bundleID, in: list), !names.contains(n) { names.append(n) } }
      return Pick(ids: hits.map(\.id).sorted(), name: names.joined(separator: ", "))
    }
    // System daemons are always listed (avconferenced runs on every Mac): they count only while they play.
    let apps = dedicated.filter { !alwaysRunning.contains($0.prefix) }
    return take(dedicated, playingOnly: true) ?? take(browsers, playingOnly: true) ?? take(apps, playingOnly: false)
      ?? Pick(ids: [], name: nil)
  }
}
