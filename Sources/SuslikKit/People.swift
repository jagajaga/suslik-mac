import Foundation

/// A person's dossier (GET /api/v1/people/:pid/dossier, gateway src/dossier.js): who they are, sourced facts, the last
/// contact, open threads both ways, contacts. `status` "building" means ask again shortly.
public struct PersonDossier: Decodable, Hashable, Sendable {
  public struct Item: Decodable, Hashable, Sendable {
    public var text: String
    public var sources: [String] = []
    public var who: String?
    public init(text: String, sources: [String] = [], who: String? = nil) { self.text = text; self.sources = sources; self.who = who }
    public init(from d: Decoder) throws {
      let c = try d.container(keyedBy: CodingKeys.self)
      text = (try? c.decode(String.self, forKey: .text)) ?? ""
      sources = (try? c.decode([String].self, forKey: .sources)) ?? []
      who = try? c.decodeIfPresent(String.self, forKey: .who)
    }
    enum CodingKeys: String, CodingKey { case text, sources, who }
  }
  public struct LastContact: Decodable, Hashable, Sendable {
    public var date: String
    public var kind: String?
    public var about: String = ""
    public init(date: String, kind: String?, about: String) { self.date = date; self.kind = kind; self.about = about }
  }
  public struct Body: Decodable, Hashable, Sendable {
    public var summary: String = ""
    public var facts: [Item] = []
    public var topics: [Item] = []
    public var threads: [Item] = []
    public var lastContact: LastContact?
    /// How many sources the dossier was written from (the cited ones are in `sources`).
    public var sourceCount: Int?
    public init(summary: String, facts: [Item], topics: [Item], threads: [Item], lastContact: LastContact?) {
      self.summary = summary; self.facts = facts; self.topics = topics; self.threads = threads; self.lastContact = lastContact
    }
    public init(from d: Decoder) throws {
      let c = try d.container(keyedBy: CodingKeys.self)
      summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
      facts = (try? c.decode([Item].self, forKey: .facts)) ?? []
      topics = (try? c.decode([Item].self, forKey: .topics)) ?? []
      threads = (try? c.decode([Item].self, forKey: .threads)) ?? []
      lastContact = try? c.decodeIfPresent(LastContact.self, forKey: .lastContact)
      sourceCount = try? c.decodeIfPresent(Int.self, forKey: .sourceCount)
    }
    enum CodingKeys: String, CodingKey { case summary, facts, topics, threads, lastContact, sourceCount }
  }
  public struct Contact: Decodable, Hashable, Sendable {
    public var kind: String
    public var value: String
    public var label: String?
    public init(kind: String, value: String, label: String? = nil) { self.kind = kind; self.value = value; self.label = label }
  }
  public struct Source: Decodable, Hashable, Sendable {
    public var id: String
    public var kind: String = ""
    public var title: String?
    public var date: String?
    public init(id: String, kind: String, title: String?, date: String?) { self.id = id; self.kind = kind; self.title = title; self.date = date }
    public init(from d: Decoder) throws {
      let c = try d.container(keyedBy: CodingKeys.self)
      id = try c.decode(String.self, forKey: .id)
      kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
      title = try? c.decodeIfPresent(String.self, forKey: .title)
      date = try? c.decodeIfPresent(String.self, forKey: .date)
    }
    enum CodingKeys: String, CodingKey { case id, kind, title, date }
  }

  public var pid: String
  public var name: String = ""
  public var status: String = "empty"
  public var contacts: [Contact] = []
  public var counts: [String: Int] = [:]
  public var dossier: Body?
  public var sources: [Source] = []
  /// When the dossier on hand was written (Unix seconds); nil when there is none yet.
  public var updatedAt: Double?

  public init(pid: String, name: String, status: String, contacts: [Contact] = [], counts: [String: Int] = [:], dossier: Body?, sources: [Source] = []) {
    self.pid = pid; self.name = name; self.status = status; self.contacts = contacts; self.counts = counts; self.dossier = dossier; self.sources = sources
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    pid = (try? c.decode(String.self, forKey: .pid)) ?? ""
    name = (try? c.decode(String.self, forKey: .name)) ?? ""
    status = (try? c.decode(String.self, forKey: .status)) ?? "empty"
    contacts = (try? c.decode([Contact].self, forKey: .contacts)) ?? []
    counts = (try? c.decode([String: Int].self, forKey: .counts)) ?? [:]
    dossier = try? c.decodeIfPresent(Body.self, forKey: .dossier)
    sources = (try? c.decode([Source].self, forKey: .sources)) ?? []
    updatedAt = try? c.decodeIfPresent(Double.self, forKey: .updatedAt)
  }
  enum CodingKeys: String, CodingKey { case pid, name, status, contacts, counts, dossier, sources, updatedAt }

  /// "S3" → the source's title and date, for the little citation under a fact.
  public func source(_ id: String) -> Source? { sources.first { $0.id == id } }
}

public extension PersonDossier.Contact {
  /// What a tap on it opens: mail, a call, their Telegram; nil for anything else (it is shown as text).
  var url: URL? {
    switch kind {
    case "email": return URL(string: "mailto:\(value)")
    case "phone": return URL(string: "tel:\(value.filter { $0.isNumber || $0 == "+" })")
    case "telegram":
      let v = value.hasPrefix("@") ? String(value.dropFirst()) : value
      return v.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } ? URL(string: "https://t.me/\(v)") : nil
    default: return nil
    }
  }

  /// Its icon: an envelope, a phone, a paper plane.
  var symbol: String { kind == "email" ? "envelope" : kind == "phone" ? "phone" : "paperplane" }
}

/// A recording's detail from Meeting Sync (GET /api/v1/meetings/v1/recordings/:id/detail through the gateway's proxy),
/// read the way the Android app's MeetingData.parseDetail reads it.
public struct MeetingDetail: Hashable, Sendable {
  public struct Action: Hashable, Sendable { public var task: String; public var owner: String; public var due: String }
  public struct Speaker: Hashable, Sendable, Identifiable {
    public var speaker: Int
    public var label: String
    public var person: String?
    public var named: Bool
    public var owner: Bool
    /// The voice behind this speaker (Meeting Sync's voice id), what naming acts on.
    public var voice: String? = nil
    /// The transcript's guess at an unnamed speaker ("Likely Ravi · 82%").
    public var guess: Guess? = nil
    public var id: Int { speaker }
    /// Neither the owner nor named yet: the People tab asks who it is.
    public var unnamed: Bool { !owner && !named }
  }
  public struct Guess: Hashable, Sendable {
    public var name: String
    public var confidence: Double?
    public var evidence: String?
    public var personId: String?
    public init(name: String, confidence: Double?, evidence: String?, personId: String?) {
      self.name = name; self.confidence = confidence; self.evidence = evidence; self.personId = personId
    }
  }
  /// One line of the transcript: who, from when to when (seconds into the recording), what.
  public struct Turn: Hashable, Sendable, Identifiable {
    public var index: Int
    public var speaker: Int
    public var start: Double
    public var end: Double
    public var text: String
    public var id: Int { index }
    public init(index: Int, speaker: Int, start: Double, end: Double, text: String) {
      self.index = index; self.speaker = speaker; self.start = start; self.end = end; self.text = text
    }
  }

  public var id: String
  public var title: String
  public var start: Date?
  public var duration: Double?
  public var description: String
  public var keyPoints: [String]
  public var decisions: [String]
  public var actions: [Action]
  public var speakers: [Speaker]
  public var place: String?
  /// Seconds each speaker talked.
  public var talk: [Int: Double]
  public var turns: [Turn] = []
  /// The audio's path under the meetings proxy ("/v1/recordings/<id>/audio"), when there is audio.
  public var audio: String? = nil
  /// Meeting Sync is still guessing who the unnamed voices are (ask again shortly).
  public var matching: Bool = false
  public var lat: Double? = nil
  public var lng: Double? = nil
  /// The picture the summary chose (Meeting Sync's `emoji`), see MeetingLook.
  public var emoji: String? = nil

  /// The speaker's name as the transcript shows it ("You" for the owner).
  public func name(of speaker: Int) -> String {
    guard let s = speakers.first(where: { $0.speaker == speaker }) else { return "Speaker \(speaker + 1)" }
    return s.owner ? "You" : s.label
  }

  /// The transcript as a text file: "[mm:ss] Speaker: text" per line (Files ▸ Transcripts).
  public var transcriptText: String {
    var out = title + "\n"
    if let s = start { out += When.dateTime(s) + "\n" }
    out += "\n"
    for t in turns { out += "[\(MeetingDetail.clock(t.start))] \(name(of: t.speaker)): \(t.text)\n" }
    return out
  }

  /// "m:ss", or "h:mm:ss" from an hour up.
  public static func clock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded(.down)))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
  }

  /// A speaker's talk time in this meeting: "Spoke 10:01 · 63%" (the People tab, the speaker picker).
  public func talkLine(_ speaker: Int) -> String {
    let total = max(1, talk.values.reduce(0, +))
    let t = talk[speaker] ?? 0
    return [String(localized: "Spoke \(MeetingDetail.clock(t))"), "\(Int((t / total * 100).rounded()))%"].joined(separator: " · ")
  }

  /// A speaker's row line (the People tabs): their talk time, and for one nobody named how sure the transcript's
  /// guess is: "Spoke 0:10 · 22% · 82% sure".
  public func speakerLine(_ s: Speaker) -> String {
    guard s.unnamed, let c = s.guess?.confidence else { return talkLine(s.speaker) }
    return talkLine(s.speaker) + " · " + String(localized: "\(Int((c * 100).rounded()))% sure")
  }

  /// `zone`: the one a time without an offset is read in (tests pin it).
  public static func parse(_ data: Data, zone: TimeZone = .current) throws -> MeetingDetail {
    guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GatewayError(status: 500, message: "Not a meeting") }
    func str(_ x: [String: Any]?, _ k: String) -> String? { (x?[k] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
    func strings(_ v: Any?) -> [String] {
      ((v as? [Any]) ?? []).compactMap { ($0 as? [String: Any]).map { $0["name"] as? String ?? "" } ?? ($0 as? String) ?? "\($0)" }
        .filter { !$0.isEmpty }
    }
    let summary = o["summary"] as? [String: Any] ?? [:]
    let actions: [Action] = ((summary["action_items"] as? [Any]) ?? []).map { x in
      if let x = x as? [String: Any] { return Action(task: x["task"] as? String ?? "", owner: x["owner"] as? String ?? "", due: x["due"] as? String ?? "") }
      return Action(task: "\(x)", owner: "", due: "")
    }
    let speakers: [Speaker] = ((o["speakers"] as? [[String: Any]]) ?? []).compactMap { x in
      guard let n = (x["speaker"] as? NSNumber)?.intValue else { return nil }
      let person = str(x, "person")
      var guess: Guess?
      if let g = x["guess"] as? [String: Any], let name = str(g, "name") {
        guess = Guess(name: name, confidence: (g["confidence"] as? NSNumber)?.doubleValue, evidence: str(g, "evidence"), personId: str(g, "person_id"))
      }
      return Speaker(speaker: n, label: x["label"] as? String ?? String(localized: "Speaker \(n + 1)"), person: person, named: x["named"] as? Bool ?? false,
                     owner: x["owner"] as? Bool ?? (person == "owner"), voice: str(x, "voice") ?? person.flatMap { $0 == "owner" ? nil : $0 },
                     guess: guess)
    }
    var turns: [Turn] = []
    var talk: [Int: Double] = [:]
    for t in (o["turns"] as? [[String: Any]]) ?? [] {
      guard let s = (t["speaker"] as? NSNumber)?.intValue else { continue }
      let len = ((t["end"] as? NSNumber)?.doubleValue ?? 0) - ((t["start"] as? NSNumber)?.doubleValue ?? 0)
      talk[s, default: 0] += max(0, len)
      turns.append(Turn(index: turns.count, speaker: s, start: (t["start"] as? NSNumber)?.doubleValue ?? 0,
                        end: (t["end"] as? NSNumber)?.doubleValue ?? 0, text: t["text"] as? String ?? ""))
    }
    let place = str(o["place_detail"] as? [String: Any], "label") ?? str(o["place"] as? [String: Any], "label")
    let geo = (o["place_detail"] as? [String: Any]) ?? (o["place"] as? [String: Any])
    var m = MeetingDetail(id: o["id"] as? String ?? "", title: str(o, "title") ?? str(summary, "title") ?? "Meeting",
                         start: MeetingDetail.time(o["meeting_start"] as? String, zone: zone), duration: (o["duration_s"] as? NSNumber)?.doubleValue,
                         description: summary["description"] as? String ?? "", keyPoints: strings(summary["key_points"]),
                         decisions: strings(summary["decisions"]), actions: actions, speakers: speakers, place: place, talk: talk)
    m.turns = turns
    m.audio = str(o, "audio")
    m.matching = o["matching"] as? Bool ?? false
    m.lat = (geo?["lat"] as? NSNumber)?.doubleValue
    m.lng = (geo?["lng"] as? NSNumber)?.doubleValue
    m.emoji = str(o, "emoji") ?? str(summary, "emoji")
    return m
  }

  /// A meeting's start as the meetings service writes it: with its offset ("2026-10-29T15:15:00+01:00", main.py
  /// `start_with_offset`, whenever the meeting is dated: a recording's and a meeting's `meeting_start`), so one instant
  /// shown in the reader's zone. Without one ("2026-10-29T15:15:00": a person's `last_seen`, a voice's meeting `date`,
  /// a meeting not dated yet) it is the meeting's own wall-clock time in a zone the payload does not name: read in
  /// [zone], so it shows as it was lived rather than shifted by a guessed offset. Python's isoformat adds
  /// microseconds when there are any: they are dropped (as the phone does), not a reason to show no time.
  static func time(_ s: String?, zone: TimeZone = .current) -> Date? {
    guard var s, !s.isEmpty else { return nil }
    s = s.replacingOccurrences(of: #"^(\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d)\.\d+"#, with: "$1", options: .regularExpression)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone
    for p in ["yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss"] {
      f.dateFormat = p
      if let d = f.date(from: s) { return d }
    }
    return nil
  }
}

/// What a suslik:// link points at: in a message, an inbox item, a search result (`GET /api/v1/find`'s `deepLink`):
///
///     chat/<id>[?message=<mid>]   a chat, scrolled to a message     chat/new     a new chat
///     meeting/<id>[?t=<s>]        a recording, at a moment           meetings     Meetings
///     person/<id>                 a person                           people       People
///     note/<path>                 a note (segments percent-encoded)  notes        Notes
///     workspace/<path>            a document in the assistant's workspace (encoded as a note)
///     file/<id>                   a file (Quick Look)                files        Files
///     inbox[/<id>]                the inbox, or one item             folder/<id>  a folder     folder/new  a new folder
///     skill/<name>[?at=<ms>]      a learned skill                    chats        the chat list
///     settings[/<page>]           Settings, or one of its pages    memory       Memory
public enum SuslikLink: Hashable, Sendable {
  case chat(Int64, message: Int64? = nil)
  case person(String)
  /// A recording, at `t` seconds into it (a moment in its transcript) or from its start.
  case meeting(String, t: Double? = nil)
  /// A note in the vault, by its path ("Projects/Spring Offsite.md").
  case note(String)
  /// A document in the assistant's workspace, by its path in there ("research/supplier-intros-2030-05-14.md").
  case workspace(String)
  /// The inbox, or one item in it.
  case inbox(String?)
  /// A learned skill, at the change a "💾 Learned" notice announced (ms), or its latest.
  case skill(name: String, at: Int64?)
  case file(String)
  case folder(Int64)
  case newChat, newFolder
  case chats, meetings, people, notes, files
  case memory
  /// Asks (feature: asks.list).
  case asks
  case settings(String?)

  public init?(_ url: URL) {
    guard url.scheme?.lowercased() == "suslik" else { return nil }
    let host = (url.host ?? "").lowercased()
    let rest = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func param(_ k: String) -> String? { query.first { $0.name == k }?.value.flatMap { $0.isEmpty ? nil : $0 } }
    // Sections without an id: suslik://meetings, suslik://inbox, suslik://settings ...
    if rest.isEmpty {
      switch host {
      case "inbox": self = .inbox(nil)
      case "chats": self = .chats
      case "meetings": self = .meetings
      case "people": self = .people
      case "notes": self = .notes
      case "files": self = .files
      case "memory": self = .memory
      case "asks": self = .asks
      case "settings": self = .settings(nil)
      default: return nil
      }
      return
    }
    let first = rest[0]
    switch host {
    case "chat":
      if first == "new", rest.count == 1 { self = .newChat; return }
      guard rest.count == 1, let n = Int64(first), n > 0 else { return nil }
      self = .chat(n, message: param("message").flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil })
    case "person": guard rest.count == 1 else { return nil }; self = .person(first)
    case "meeting":
      guard rest.count == 1 else { return nil }
      self = .meeting(first, t: param("t").flatMap { Double($0) }.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
    case "note", "workspace":
      // The path as written, decoded once ("..", a leading "/" and absolute paths too): the server normalises what the
      // bot got wrong and refuses what it must. Read from the link's text, as the path components would drop "//".
      var enc = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
      if enc.hasPrefix("/") { enc.removeFirst() }
      while enc.hasSuffix("/") { enc.removeLast() }
      guard let p = DeepLink.documentPath(enc) else { return nil }
      self = host == "note" ? .note(p) : .workspace(p)
    case "inbox": guard rest.count == 1 else { return nil }; self = .inbox(first)
    case "file": guard rest.count == 1 else { return nil }; self = .file(first)
    case "folder":
      if first == "new", rest.count == 1 { self = .newFolder; return }
      guard rest.count == 1, let n = Int64(first) else { return nil }
      self = .folder(n)
    case "settings": guard rest.count == 1 else { return nil }; self = .settings(first)
    // A connector or add-on the assistant proposed (its Inbox item): Settings ▸ Connections opens its approval sheet,
    // as Android's link does (letters, digits, - and _ only).
    case "connector-proposal":
      guard rest.count == 1, first.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil else { return nil }
      self = .settings("connections-\(first)")
    case "skill":
      guard rest.count == 1, SkillNotice.validName(first) else { return nil }
      self = .skill(name: first, at: param("at").flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil })
    default: return nil
    }
  }

  public init?(string: String) {
    guard let u = URL(string: string) else { return nil }
    self.init(u)
  }

  /// "suslik://note/Projects/Spring%20Offsite.md"
  public static func noteURL(_ path: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "()[]?#")
    return "suslik://note/" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
  }

  /// "suslik://workspace/research/supplier%20intros.md"
  public static func workspaceURL(_ path: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "()[]?#+%")
    return "suslik://workspace/" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
  }

  /// The `.suslikShow` target this link opens in the app ("note:<path>", "inbox:<id>", …). A chat is "open:<id>[:<mid>]":
  /// opened as a click in the list opens it, so it is read only as far as he sees it (RootView.show).
  public var showTarget: String {
    switch self {
    case .chat(let id, let m): m.map { "open:\(id):\($0)" } ?? "open:\(id)"
    case .person(let id): "person:\(id)"
    case .meeting(let id, let t): t.map { "meeting:\(id):at:\(Int($0))" } ?? "meeting:\(id)"
    case .note(let p): "note:\(p)"
    case .workspace(let p): "workspace:\(p)"
    case .inbox(let id): id.map { "inbox:\($0)" } ?? "inbox"
    case .skill(let n, let at): at.map { "skill:\(n):\($0)" } ?? "skill:\(n)"
    case .file(let id): "file:\(id)"
    case .folder(let id): "folder:\(id)"
    case .newChat: "new-chat"
    case .newFolder: "new-folder"
    case .chats: "chats"
    case .meetings: "meetings"
    case .people: "people"
    case .notes: "notes"
    case .files: "files"
    case .memory: "memory"
    case .asks: "asks"
    case .settings(let p): p.map { "settings:\($0)" } ?? "settings"
    }
  }
}

/// Editing a person (feature: people.rename): what the editor sends for a name or an alias typed.
public enum PersonEdit {
  /// The name as sent: trimmed, and nothing for a blank one.
  public static func clean(_ text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
  }

  /// The new name to send for [card], or nothing when it is blank or unchanged (Save then only closes the sheet).
  public static func rename(_ card: PersonCard, to text: String) -> String? {
    guard let t = clean(text), t != card.name else { return nil }
    return t
  }
}
