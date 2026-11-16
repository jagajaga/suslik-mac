import Foundation

// feature: search.universal
/// Universal search (`GET /api/v1/find`, docs/API.md "Find (universal search)" in suslik-gateway): people, folders,
/// chats, meetings, files, notes, inbox items, messages and the app's own actions, grouped, with a top hit.

/// A moment inside a meeting's transcript that matched (the gateway rolls transcript lines up into their meeting).
public struct FindMoment: Hashable, Sendable, Codable {
  public var t: Double
  public var snippet: String
  public var highlights: [Range<Int>]
  public init(t: Double, snippet: String, highlights: [Range<Int>] = []) { self.t = t; self.snippet = snippet; self.highlights = highlights }
}

public struct FindItem: Hashable, Sendable, Identifiable, Codable {
  /// The group: person, folder, chat, meeting, file, note, inbox, message, action.
  public var type: String
  /// The finer kind ("line" for an old-style transcript moment; else as `type`).
  public var kind: String
  public var ref: String
  public var title: String
  public var subtitle: String?
  public var snippet: String
  /// UTF-16 offsets into `snippet` (the server is JavaScript) / `title`.
  public var highlights: [Range<Int>]
  public var titleHighlights: [Range<Int>]
  public var why: [String]
  public var deepLink: String?
  public var at: Date?
  public var score: Double
  public var emoji: String?
  public var chatId: Int64?
  public var messageId: Int64?
  public var meetingId: String?
  public var t: Double?
  public var personId: String?
  public var fileId: String?
  public var mime: String?
  public var size: Int64?
  public var path: String?
  public var moment: FindMoment?

  public var id: String { ref }

  public init(type: String, kind: String? = nil, ref: String, title: String, subtitle: String? = nil, snippet: String = "",
              highlights: [Range<Int>] = [], titleHighlights: [Range<Int>] = [], why: [String] = [], deepLink: String? = nil,
              at: Date? = nil, score: Double = 0) {
    self.type = type; self.kind = kind ?? type; self.ref = ref; self.title = title; self.subtitle = subtitle; self.snippet = snippet
    self.highlights = highlights; self.titleHighlights = titleHighlights; self.why = why; self.deepLink = deepLink; self.at = at; self.score = score
  }

  /// An old-style transcript moment: a whole row that opens the meeting at `t`.
  public var isLine: Bool { kind == "line" }

  /// Where the row goes.
  public var link: SuslikLink? { deepLink.flatMap { SuslikLink(string: $0) } }

  /// Where the moment line under a meeting goes: the meeting at that time.
  public var momentLink: SuslikLink? {
    guard let m = moment, let id = meetingId ?? { if case .meeting(let id, _)? = link { id } else { nil } }() else { return nil }
    return .meeting(id, t: m.t)
  }

  init(_ j: J) {
    func ranges(_ a: J) -> [Range<Int>] {
      a.array.compactMap { p in
        let v = p.array
        guard v.count == 2, let s = v[0].int, let e = v[1].int, s >= 0, e > s else { return nil }
        return s..<e
      }
    }
    self.init(type: j["type"].str ?? "message", kind: j["kind"].str, ref: j["ref"].str ?? UUID().uuidString, title: j["title"].string,
              subtitle: j["subtitle"].str, snippet: j["snippet"].string, highlights: ranges(j["highlights"]),
              titleHighlights: ranges(j["titleHighlights"]), why: j["why"].array.compactMap(\.str), deepLink: j["deepLink"].str,
              at: j["at"].double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) : nil },
              score: j["score"].double ?? 0)
    emoji = j["emoji"].str
    chatId = j["chatId"].int64
    messageId = j["messageId"].int64
    meetingId = j["meetingId"].str
    t = j["t"].double
    personId = j["personId"].str
    fileId = j["fileId"].str
    mime = j["mime"].str
    size = j["size"].int64
    path = j["path"].str
    if j["moment"].exists, let mt = j["moment"]["t"].double {
      moment = FindMoment(t: mt, snippet: j["moment"]["snippet"].string, highlights: ranges(j["moment"]["highlights"]))
    }
  }
}

public struct FindGroup: Hashable, Sendable, Identifiable {
  public var type: String
  public var title: String
  public var total: Int
  public var more: Bool
  public var cursor: String?
  public var items: [FindItem]
  public var id: String { type }
  public init(type: String, title: String, total: Int, more: Bool = false, cursor: String? = nil, items: [FindItem]) {
    self.type = type; self.title = title; self.total = total; self.more = more; self.cursor = cursor; self.items = items
  }
}

/// A part of the query the server understood as a filter (from:greg, in:"Folder", type:meeting, after:2026-10 ...).
public struct FindChip: Hashable, Sendable, Identifiable {
  /// person, folder, type, has, after, before, date.
  public var kind: String
  public var value: String
  /// What he typed for it, to take it out of the query.
  public var raw: String
  public var id: String { raw.isEmpty ? "\(kind):\(value)" : raw }
  public init(kind: String, value: String, raw: String) { self.kind = kind; self.value = value; self.raw = raw }
}

/// A query word and the other words it was taken to mean ("fundation" → "foundation", why: typo).
public struct FindExpansion: Hashable, Sendable {
  public var term: String
  public var forms: [(word: String, why: String)]
  public init(term: String, forms: [(word: String, why: String)]) { self.term = term; self.forms = forms }
  public static func == (a: Self, b: Self) -> Bool {
    a.term == b.term && a.forms.map(\.word) == b.forms.map(\.word) && a.forms.map(\.why) == b.forms.map(\.why)
  }
  public func hash(into h: inout Hasher) { h.combine(term); h.combine(forms.map(\.word)) }
}

public struct FindResults: Hashable, Sendable {
  public var text: String
  public var terms: [String]
  public var expansions: [FindExpansion]
  public var chips: [FindChip]
  public var groups: [FindGroup]
  public var topHit: FindItem?
  public var tookMs: Double?

  public init(text: String = "", terms: [String] = [], expansions: [FindExpansion] = [], chips: [FindChip] = [],
              groups: [FindGroup] = [], topHit: FindItem? = nil, tookMs: Double? = nil) {
    self.text = text; self.terms = terms; self.expansions = expansions; self.chips = chips; self.groups = groups; self.topHit = topHit; self.tookMs = tookMs
  }

  public var isEmpty: Bool { groups.allSatisfy { $0.items.isEmpty } }

  static func parse(_ j: J) -> FindResults {
    let q = j["query"]
    return FindResults(
      text: q["text"].string,
      terms: q["terms"].array.compactMap(\.str),
      expansions: q["expansions"].array.map { e in
        FindExpansion(term: e["term"].string, forms: e["forms"].array.compactMap { f in f["word"].str.map { ($0, f["why"].str ?? "") } })
      },
      chips: q["filters"]["chips"].array.compactMap { c in
        guard let kind = c["kind"].str else { return nil }
        return FindChip(kind: kind, value: c["value"].str ?? c["raw"].string, raw: c["raw"].string)
      },
      groups: j["groups"].array.compactMap { g in
        guard let type = g["type"].str else { return nil }
        let items = g["items"].array.map(FindItem.init)
        return FindGroup(type: type, title: g["title"].str ?? type, total: g["total"].int ?? items.count, more: g["more"].bool ?? false,
                         cursor: g["cursor"].str, items: items)
      },
      topHit: j["topHit"].exists ? FindItem(j["topHit"]) : nil,
      tookMs: j["tookMs"].double)
  }

  /// The small "why" hint for an item that matched in a way he might not expect: "typo: fundation → foundation",
  /// "translit: grisha → гриша", "layout: ghbdtn → привет", "stem: встреча → встречи". Nil for a plain match.
  public func hint(for item: FindItem) -> (why: String, from: String, to: String)? {
    for why in ["typo", "layout", "translit", "stem"] where item.why.contains(why) {
      for e in expansions {
        if let f = e.forms.first(where: { $0.why == why }) { return (why, e.term, f.word) }
      }
      return (why, "", "")
    }
    return nil
  }
}

public extension SectionsBackend {
  /// One search. [types] limits it to those groups; [cursor] (a group's, with its one type) is the next page.
  func find(_ q: String, types: [String] = [], limit: Int? = nil, cursor: String? = nil) async throws -> FindResults {
    var query = [URLQueryItem(name: "q", value: q)]
    if !types.isEmpty { query.append(URLQueryItem(name: "types", value: types.joined(separator: ","))) }
    if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
    if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
    return FindResults.parse(try J.parse(try await sectionsData("GET", "api/v1/find", query: query, body: nil)))
  }

  /// The item was opened from the results (the server ranks what he opens often higher).
  func findOpened(ref: String) async throws {
    _ = try await sectionsData("POST", "api/v1/find/opened", query: [], body: JSONBody.data(["ref": ref]))
  }
}

/// Spans of `text` given as UTF-16 offsets (as the server counts), clamped and turned into String ranges.
public enum FindText {
  public static func ranges(_ spans: [Range<Int>], in text: String) -> [Range<String.Index>] {
    let u = text.utf16
    return spans.compactMap { r in
      guard r.lowerBound < u.count else { return nil }
      let lo = u.index(u.startIndex, offsetBy: r.lowerBound)
      let hi = u.index(u.startIndex, offsetBy: min(r.upperBound, u.count))
      // A span inside a character (half of an emoji, a combining mark): widened to the whole character.
      let a = String.Index(lo, within: text) ?? text.rangeOfComposedCharacterSequence(at: lo).lowerBound
      let b = hi == text.endIndex ? text.endIndex : String.Index(hi, within: text) ?? text.rangeOfComposedCharacterSequence(at: hi).upperBound
      guard a < b else { return nil }
      return a..<b
    }
  }

  /// "12:34", "1:02:03" for a moment's time.
  public static func clock(_ s: Double) -> String {
    let x = max(0, Int(s)), h = x / 3600, m = x / 60 % 60, sec = x % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
  }

  /// The query with a chip's text taken out ("from:greg sample" without "from:greg" → "sample").
  public static func removing(_ chip: FindChip, from q: String) -> String {
    var s = q
    if !chip.raw.isEmpty, let r = s.range(of: chip.raw) { s.removeSubrange(r) }
    else if let r = s.range(of: "\(chip.kind):\(chip.value)", options: .caseInsensitive) { s.removeSubrange(r) }
    return s.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
  }
}

/// The search list's first group: the chats on this Mac whose titles hold every word he typed (any case, accents, ё as
/// е), at once, before the server answers. A query with a filter (from:, in:, type:meeting, has:file, after: ...) is the
/// server's alone, except type:chat. feature: search.universal
public enum LocalChatFind {
  static let filters = ["from:", "with:", "in:", "type:", "has:", "after:", "before:"]

  /// [chats] in the order given (the list's: pinned, then newest); at most [limit].
  public static func items(_ chats: [Chat], query: String, limit: Int = 50) -> [FindItem] {
    var terms: [String] = [], without: [String] = []
    for t in tokens(query) {
      let low = t.lowercased()
      if low == "type:chat" || low == "type:chats" { continue }
      if filters.contains(where: low.hasPrefix) { return [] }
      // A bare date (2026-10) is a filter too.
      if low.range(of: #"^\d{4}(-\d{2}){0,2}$"#, options: .regularExpression) != nil { return [] }
      if t.hasPrefix("-"), t.count > 1 { without.append(String(t.dropFirst())); continue }
      let w = t.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
      if !w.isEmpty { terms.append(w) }
    }
    guard !terms.isEmpty else { return [] }
    var out: [FindItem] = []
    var seen = Set<Int64>()
    for c in chats where !seen.contains(c.id) {
      let title = c.displayTitle as NSString
      var spans: [Range<Int>] = []
      var all = true
      for term in terms {
        let found = ranges(of: term, in: title)
        if found.isEmpty { all = false; break }
        spans += found
      }
      guard all, !without.contains(where: { !ranges(of: $0, in: title).isEmpty }) else { continue }
      seen.insert(c.id)
      var item = FindItem(type: "chat", ref: "chat:\(c.id)", title: c.displayTitle, snippet: c.lastMessage.map { Markdown.preview($0.text) } ?? "",
                          titleHighlights: merged(spans), why: ["title"], deepLink: "suslik://chat/\(c.id)",
                          at: c.updatedAt > 0 ? Date(timeIntervalSince1970: c.updatedAt) : nil)
      item.chatId = c.id
      item.emoji = c.avatar.emoji.isEmpty ? nil : c.avatar.emoji
      out.append(item)
      if out.count >= limit { break }
    }
    return out
  }

  /// The words of the query; "exact phrase" in quotes is one.
  static func tokens(_ q: String) -> [String] {
    var out: [String] = [], cur = "", quoted = false
    for ch in q {
      if ch == "\"" { quoted.toggle(); cur.append(ch); continue }
      if ch.isWhitespace && !quoted { if !cur.isEmpty { out.append(cur) }; cur = "" } else { cur.append(ch) }
    }
    if !cur.isEmpty { out.append(cur) }
    return out
  }

  /// Where [term] is in [text], as UTF-16 offsets (as the server counts).
  static func ranges(of term: String, in text: NSString) -> [Range<Int>] {
    var out: [Range<Int>] = []
    var from = 0
    while from < text.length {
      let r = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], range: NSRange(location: from, length: text.length - from))
      guard r.location != NSNotFound, r.length > 0 else { break }
      out.append(r.location..<(r.location + r.length))
      from = r.location + r.length
    }
    return out
  }

  static func merged(_ spans: [Range<Int>]) -> [Range<Int>] {
    var out: [Range<Int>] = []
    for s in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = out.last, s.lowerBound <= last.upperBound { out[out.count - 1] = last.lowerBound..<max(last.upperBound, s.upperBound) } else { out.append(s) }
    }
    return out
  }
}
