import Foundation

/// The call service a browser tab is on, from its address: a call in Chrome is recorded as "Google Meet" when the
/// front tab says so. Read only when the browser already lets Suslik ask it (Automation granted before); Suslik never
/// asks for that permission itself.
public enum BrowserMeetings {
  /// Host (and path prefix) → the name the recording gets.
  static let services: [(host: String, path: String, name: String)] = [
    ("meet.google.com", "", "Google Meet"),
    ("teams.microsoft.com", "", "Microsoft Teams"),
    ("teams.live.com", "", "Microsoft Teams"),
    ("zoom.us", "/wc", "Zoom"),
    ("app.zoom.us", "", "Zoom"),
    ("web.telegram.org", "", "Telegram"),
    ("web.whatsapp.com", "", "WhatsApp"),
    ("app.slack.com", "/huddle", "Slack"),
    ("discord.com", "/channels", "Discord"),
    ("whereby.com", "", "Whereby"),
    ("webex.com", "", "Webex"),
    ("meet.jit.si", "", "Jitsi Meet"),
  ]

  /// The first of `urls` (the browser's tabs, the front one first) that is a call service's, by its name.
  public static func name(_ urls: [String]) -> String? {
    for s in urls {
      guard let u = URL(string: s), let host = u.host?.lowercased() else { continue }
      for svc in services where host == svc.host || host.hasSuffix("." + svc.host) {
        if svc.path.isEmpty || u.path.lowercased().hasPrefix(svc.path) { return svc.name }
      }
    }
    return nil
  }
}
