import Foundation

/// Suslik's deep links (the Android app's SusLink grammar), from other apps, notifications and the bot's inbox:
///
///     suslik://chats                          the chat list
///     suslik://chat/<chatId>[?message=<id>]   a chat, at a message
///     suslik://meetings | meeting/<id>[?tab=] Meetings, or one recording
///     suslik://people[/<page>]                People, or one of its pages (voices)
///     suslik://person/<id>[?tab=]             a person
///     suslik://notes | note/<vault path>      Notes, or one note ('/' kept, the rest percent-encoded)
///     suslik://workspace/<path>               a document in the assistant's workspace (same encoding as a note)
///     suslik://skill/<name>[?at=<ms>]         a learned skill
///     suslik://map[/person/<id>|/meeting/<id>] the meetings map
///     suslik://inbox[/<id>]                   the bot's inbox, or one item
///     suslik://favourites                     the starred messages
///     suslik://asks                           Asks: the questions people asked (feature: asks.list)
///     suslik://memory                         Memory: is it working, what it knows, what needs you (feature: memory.page)
///     suslik://memory/details                 Memory ▸ Details; suslik://memory/review/<kind> a review screen
///     suslik://settings[/<page>]              Settings, or one of its pages
public enum DeepLink: Hashable, Sendable {
  case chats
  case chat(id: Int64, message: Int64?)
  case meetings
  case meeting(id: String, tab: String?)
  case people(page: String?)
  case person(id: String, tab: String?)
  case notes
  /// The path as the link has it, decoded and otherwise untouched: the server is the authority on what it may open,
  /// and it opens what the bot got wrong ("../../../home/node/.openclaw/workspace/x.md", "/home/...") too.
  case note(path: String)
  /// A document in the assistant's (OpenClaw's) workspace, by its path in there.
  case workspace(path: String)
  case skill(name: String, at: Int64?)
  case map(person: String?, meeting: String?)
  case inbox(id: String?)
  case favourites
  case asks
  /// part: "details" or "review/<kind>" (Memory ▸ Details, a review screen); nil: the page.
  case memory(part: String? = nil)
  case settings(page: String?)

  public init?(_ url: URL) { self.init(string: url.absoluteString) }

  /// Nil for anything that is not a well-formed suslik:// link.
  public init?(string: String) {
    let prefix = "suslik://"
    guard string.count >= prefix.count, string.prefix(prefix.count).lowercased() == prefix else { return nil }
    var rest = String(string.dropFirst(prefix.count))
    var query = ""
    if let q = rest.firstIndex(of: "?") { query = String(rest[rest.index(after: q)...]); rest = String(rest[..<q]) }
    if let h = rest.firstIndex(of: "#") { rest = String(rest[..<h]) }
    if let h = query.firstIndex(of: "#") { query = String(query[..<h]) }
    while rest.hasSuffix("/") { rest.removeLast() }
    let host: String, path: String
    if let s = rest.firstIndex(of: "/") { host = rest[..<s].lowercased(); path = String(rest[rest.index(after: s)...]) }
    else { host = rest.lowercased(); path = "" }
    let params: [String: String] = Dictionary(query.split(separator: "&").compactMap { kv -> (String, String)? in
      let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
      guard p.count == 2 else { return nil }
      return (p[0], p[1])
    }, uniquingKeysWith: { a, _ in a })
    func dec(_ s: String) -> String? { s.replacingOccurrences(of: "+", with: "%2B").removingPercentEncoding }
    /// One path segment, decoded, non-empty.
    func single(_ s: String) -> String? {
      guard !s.isEmpty, !s.contains("/"), let d = dec(s), !d.isEmpty else { return nil }
      return d
    }
    func tab() -> String? { params["tab"].flatMap(dec).flatMap { $0.isEmpty ? nil : $0 } }

    switch host {
    case "chats": guard path.isEmpty else { return nil }; self = .chats
    case "chat":
      guard let id = Int64(path), id > 0 else { return nil }
      var message: Int64?
      if let m = params["message"] {
        guard let n = Int64(m), n >= 0 else { return nil }
        message = n > 0 ? n : nil
      }
      self = .chat(id: id, message: message)
    case "meetings": guard path.isEmpty else { return nil }; self = .meetings
    case "meeting": guard let id = single(path) else { return nil }; self = .meeting(id: id, tab: tab())
    case "people":
      if path.isEmpty { self = .people(page: nil) } else { guard let p = single(path) else { return nil }; self = .people(page: p) }
    case "person": guard let id = single(path) else { return nil }; self = .person(id: id, tab: tab())
    case "notes": guard path.isEmpty else { return nil }; self = .notes
    case "note", "workspace":
      // Not refused for "..", a leading "/" or an absolute path: the server normalises what the bot got wrong and
      // refuses what it must (CONTRACT: workspace documents). Only what cannot be a path at all is refused here.
      guard let p = DeepLink.documentPath(path) else { return nil }
      self = host == "note" ? .note(path: p) : .workspace(path: p)
    case "skill":
      guard path.range(of: #"^[a-z0-9][a-z0-9._-]{0,99}$"#, options: .regularExpression) != nil else { return nil }
      self = .skill(name: path, at: params["at"].flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil })
    case "map":
      if path.isEmpty { self = .map(person: nil, meeting: nil); return }
      let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 2, let id = single(parts[1]) else { return nil }
      switch parts[0] {
      case "person": self = .map(person: id, meeting: nil)
      case "meeting": self = .map(person: nil, meeting: id)
      default: return nil
      }
    case "inbox":
      if path.isEmpty { self = .inbox(id: nil) } else { guard let id = single(path) else { return nil }; self = .inbox(id: id) }
    case "favourites": guard path.isEmpty else { return nil }; self = .favourites
    case "asks": guard path.isEmpty else { return nil }; self = .asks
    case "memory":
      if path.isEmpty { self = .memory() }
      else if path == "details" || (path.hasPrefix("review/") && ["duplicate", "junk_person", "bad_date"].contains(String(path.dropFirst(7)))) {
        self = .memory(part: path)
      } else { return nil }
    case "settings":
      if path.isEmpty { self = .settings(page: nil) } else { guard let p = single(path) else { return nil }; self = .settings(page: p) }
    default: return nil
    }
  }

  /// What `.suslikShow` carries for this link (RootView.show and SectionsModel.show): "chat:<id>[:<messageId>]",
  /// "meeting:<id>[:<tab>]", "person:<id>", "people", "voices", "note:<path>" (everything after the first colon),
  /// "skill:<name>[:<ms>]", "inbox[:<id>]", "map[:...]", "memory", "settings[:<page>]" ...
  public var showTarget: String {
    switch self {
    case .chats: "chats"
    case .chat(let id, let m): m.map { "chat:\(id):\($0)" } ?? "chat:\(id)"
    case .meetings: "meetings"
    case .meeting(let id, let tab): tab.map { "meeting:\(id):\($0)" } ?? "meeting:\(id)"
    case .people(let p): p == "voices" ? "voices" : "people"
    case .person(let id, _): "person:\(id)"
    case .notes: "notes"
    case .note(let p): "note:\(p)"
    case .workspace(let p): "workspace:\(p)"
    case .skill(let n, let at): at.map { "skill:\(n):\($0)" } ?? "skill:\(n)"
    case .map(let person, let meeting): person.map { "map:person:\($0)" } ?? meeting.map { "map:meeting:\($0)" } ?? "map"
    case .inbox(let id): id.map { "inbox:\($0)" } ?? "inbox"
    case .favourites: "favourites"
    case .asks: "asks"
    case .memory(let part): part.map { "memory:" + $0.replacingOccurrences(of: "/", with: "-") } ?? "memory"
    case .settings(let p): p.map { "settings:\($0)" } ?? "settings"
    }
  }

  /// The link written back (the inverse of parsing, for the forms this app makes).
  public var url: URL {
    func enc(_ s: String, keepSlash: Bool = false) -> String {
      var allowed = CharacterSet.alphanumerics
      allowed.insert(charactersIn: "-._~" + (keepSlash ? "/" : ""))
      return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
    let s: String = switch self {
    case .chats: "chats"
    case .chat(let id, let m): "chat/\(id)" + (m.map { "?message=\($0)" } ?? "")
    case .meetings: "meetings"
    case .meeting(let id, let tab): "meeting/\(enc(id))" + (tab.map { "?tab=\(enc($0))" } ?? "")
    case .people(let p): "people" + (p.map { "/\(enc($0))" } ?? "")
    case .person(let id, let tab): "person/\(enc(id))" + (tab.map { "?tab=\(enc($0))" } ?? "")
    case .notes: "notes"
    case .note(let p): "note/\(enc(p, keepSlash: true))"
    case .workspace(let p): "workspace/\(enc(p, keepSlash: true))"
    case .skill(let n, let at): "skill/\(n)" + (at.map { "?at=\($0)" } ?? "")
    case .map(let person, let meeting): "map" + (person.map { "/person/\(enc($0))" } ?? meeting.map { "/meeting/\(enc($0))" } ?? "")
    case .inbox(let id): "inbox" + (id.map { "/\(enc($0))" } ?? "")
    case .favourites: "favourites"
    case .asks: "asks"
    case .memory(let part): "memory" + (part.map { "/" + $0 } ?? "")
    case .settings(let p): "settings" + (p.map { "/\(enc($0))" } ?? "")
    }
    return URL(string: "suslik://" + s)!
  }

  /// A note's or a workspace document's path from the link's percent-encoded rest (after "note/"): decoded once, a
  /// literal "+" kept; nil when empty, not valid percent-encoding, or holding a NUL. "..", "/" and "\\" pass.
  public static func documentPath(_ encoded: String) -> String? {
    guard let p = encoded.replacingOccurrences(of: "+", with: "%2B").removingPercentEncoding, !p.isEmpty, !p.contains("\0") else { return nil }
    return p
  }
}
