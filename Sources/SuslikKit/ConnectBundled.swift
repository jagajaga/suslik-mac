import Foundation

// feature: connect.list
/// What this app knows of Connections before a server answers: the six connections and the catalog of More connectors
/// as the contract lists them (Oura as the connector framework's catalog has it) (ids, titles, what each adds and reads, its steps and fields), with no state: every one
/// "off", and `ConnectionsModel.known` false, so nothing claims to be connected. A first-ever open draws this at once;
/// the server's answer replaces it (and is kept on this Mac for the next open, ConnectCache).
public extension Connections {
  static let bundled = Connections(
    connections: [
      Connection(id: "google", title: "Gmail and Calendar", blurb: "Your assistant reads your mail and calendar, and drafts replies for you to send.",
                 kind: .signin, state: .off),
      Connection(id: "whatsapp", title: "WhatsApp", blurb: "Import your WhatsApp chats from your Google Drive backup into Suslik's memory.",
                 kind: .signin, state: .off),
      Connection(id: "telegram", title: "Telegram account", blurb: "Import your Telegram chats into Suslik's memory.", kind: .signin, state: .off),
      Connection(id: "bot", title: "Telegram bot", blurb: "Talk to your assistant in Telegram, from any device.", kind: .token, state: .off),
      Connection(id: "meetings", title: "Meeting notes", blurb: "Transcribes and summarises the meetings you record on your devices.",
                 kind: .toggle, state: .off),
      Connection(id: "tailnet", title: "Tailscale", blurb: "Reach your server privately from your own devices, without the public address.",
                 kind: .toggle, state: .off),
    ],
    more: MoreConnections(connectors: MoreConnector.bundled))
}

public extension MoreConnector {
  /// The contract's connectors (docs/API.md "Connections" → "More connectors"), states left out.
  static let bundled: [MoreConnector] = [
    MoreConnector(id: "slack", title: "Slack", blurb: "Search and read your Slack; writes only after you approve the text.",
                  reads: "Reads the channels and messages your Slack account can see.", kind: .form, multiple: true,
                  fields: [
                    Field(name: "label", label: "Workspace nickname", placeholder: "work", pattern: "^[a-z][a-z0-9_]{0,15}$",
                          hint: "a-z, 0-9, _; starts with a letter"),
                    Field(name: "token", label: "User OAuth Token", secret: true, placeholder: "xoxp-…", pattern: "^xoxp-[A-Za-z0-9-]{20,250}$",
                          hint: "starts with xoxp-"),
                  ],
                  steps: ["Open the link: Slack creates a small app for your workspace from Suslik's manifest.", "Install it to your workspace.",
                          "In OAuth & Permissions, copy the User OAuth Token (xoxp-…) and paste it here."],
                  link: Link(title: "Create the Slack app", url: URL(string: "https://api.slack.com/apps?new_app=1")!)),
    MoreConnector(id: "garmin", title: "Garmin", blurb: "Your sleep, HRV, workouts and daily health report.",
                  reads: "Reads your Garmin Connect health data; changes nothing there.", kind: .form,
                  fields: [
                    Field(name: "email", label: "Garmin email", placeholder: "you@example.com", pattern: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#,
                          hint: "the email you sign in to Garmin Connect with"),
                    Field(name: "password", label: "Garmin password", secret: true),
                  ],
                  steps: ["Sign in with your Garmin Connect email and password.", "If Garmin emails you a code, enter it on the next screen."]),
    // The connector framework's first catalog connector (spec §3): signed in through Oura's page, or with a personal token.
    MoreConnector(id: "oura", title: "Oura", blurb: "Your sleep, readiness and activity, and how they trend.",
                  reads: "Reads your Oura sleep, readiness and activity; changes nothing there.", kind: .form,
                  steps: ["Register an Oura API application at cloud.ouraring.com/oauth/applications.",
                          "Put its client ID and secret in Settings ▸ Secrets, then sign in."],
                  source: .catalog,
                  auth: [Auth(kind: .oauth2, label: "Sign in with Oura"),
                         Auth(kind: .token, label: "Use a personal token",
                              field: Field(name: "token", label: "Personal access token", secret: true, placeholder: "Paste the token from cloud.ouraring.com",
                                           pattern: "^[A-Za-z0-9_-]{20,200}$", hint: "20 or more letters, digits, - and _"))],
                  on: true, memory: Memory(on: false)),
    MoreConnector(id: "fireflies", title: "Fireflies", blurb: "Meetings Fireflies recorded become notes.", reads: "Reads your Fireflies transcripts.",
                  kind: .keys),
    MoreConnector(id: "flights", title: "Flight prices", blurb: "Live flight prices and the cheapest days to fly.", reads: "Searches flights; books nothing.",
                  kind: .keys),
  ]
}

/// The last answer of `GET /api/v1/connect` for one server, kept on this Mac so Connections, the first run's step and
/// the catalog draw at once and still show something offline. It holds what the page shows (states, account names),
/// never a value he typed: the server sends none back, and never a sign-in under way (Connections.withoutSignIns).
/// Forgotten when he signs out.
public struct ConnectCache: Sendable {
  public let file: URL

  public init(server: String, dir: URL = ConnectCache.directory) {
    let name = (ServerAddress.normalize(server) ?? server).map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
    file = dir.appendingPathComponent("connect-" + String(name.prefix(120)) + ".json")
  }

  /// ~/Library/Caches/<the app>/Suslik.
  public static var directory: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik", isDirectory: true)
  }

  public func read() -> Data? { try? Data(contentsOf: file) }

  public func write(_ d: Data) {
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Connections.withoutSignIns(d).write(to: file, options: [.atomic, .completeFileProtection])
  }

  public func forget() { try? FileManager.default.removeItem(at: file) }
}
