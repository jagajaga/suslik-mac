import Foundation

// feature: connect.list
/// What this app knows of Connections before a server answers: the six connections as the contract lists them, and the
/// extension catalogue it ships (Resources/connect/catalog.json, `Extensions.bundled`), also as the old More connectors
/// for the screens that still draw those; with no state: every one "off", and `ConnectionsModel.known` false, so
/// nothing claims to be connected. A first-ever open draws this at once; the server's answer replaces it (and is kept
/// on this Mac for the next open, ConnectCache).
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
    more: MoreConnections(connectors: MoreConnector.bundled),
    extensions: Extensions.bundled)
}

public extension MoreConnector {
  /// The shipped catalogue as the old More connectors (docs/API.md "Connections" → "More connectors"), states left out.
  static let bundled: [MoreConnector] = (Extensions.bundled?.extensions ?? []).map(MoreConnector.init(catalogue:))

  /// [e] as an older server's connector, read by its sign-in kind: keys is a keys connector; a form or a token way its
  /// form (several accounts when it asks for a nickname); oauth2 the connector framework's ways in.
  init(catalogue e: Extension) {
    let framework = e.ways.contains { $0.kind == .oauth2 }
    let form = framework ? nil : e.ways.first { $0.kind == .form || $0.kind == .token }
    let fields = form?.fields ?? []
    let auth: [Auth] = framework ? e.ways.compactMap { w in
      switch w.kind {
      case .oauth2: Auth(kind: .oauth2, label: w.label)
      case .token: Auth(kind: .token, label: w.label, field: w.fields.first { $0.secret } ?? w.fields.first)
      case .form: Auth(kind: .form, label: w.label)
      case .needsNothing: Auth(kind: .none, label: w.label)
      case .keys, .deviceLink, .embeddedWeb, .unknown: nil
      }
    } : []
    // What it reads, the page that helps set it up and the keys it needs, as the extension says them.
    self.init(id: e.id, title: e.title, blurb: e.blurb, reads: e.reads, kind: e.kind == .keys ? .keys : .form,
              multiple: fields.contains { $0.name == "label" }, fields: fields, steps: e.ways.first?.steps ?? [],
              link: e.link.map { Link(title: $0.title, url: $0.url) }, needsKeys: e.needs, source: framework ? .catalog : nil, auth: auth,
              on: framework ? true : nil, memory: e.memory.map { Memory(on: $0.on, episodes: $0.episodes, ready: $0.ready) })
  }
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
