import Foundation
import Observation

// @-mentions in the composer and in sent messages (gateway docs/MENTIONS.md): the message text keeps the readable token
// ("@Greg Smith"), `mentions` says what each token is (a stable ref, the label at the time, UTF-16 offset and length over
// the text, as Telegram's text-mention entities). The gateway resolves them into a context block for the bot.

/// One @-mention of a message: what the server stores and returns (`deepLink` and `type` come from it; a send needs
/// ref, label, offset, length and, for a meeting at a moment, t).
public struct Mention: Codable, Hashable, Sendable {
  public var type: String
  public var ref: String
  public var label: String
  /// UTF-16 code units over the message text (NSString's and JavaScript's units).
  public var offset: Int
  public var length: Int
  public var deepLink: String?
  /// Seconds into a meeting.
  public var t: Double?

  public init(type: String? = nil, ref: String, label: String, offset: Int, length: Int, deepLink: String? = nil, t: Double? = nil) {
    self.type = type ?? MentionRef.type(of: ref); self.ref = ref; self.label = label; self.offset = offset; self.length = length
    self.deepLink = deepLink; self.t = t
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    ref = try c.decode(String.self, forKey: .ref)
    label = (try? c.decode(String.self, forKey: .label)) ?? ""
    offset = (try? c.decode(Int.self, forKey: .offset)) ?? 0
    length = (try? c.decode(Int.self, forKey: .length)) ?? 0
    deepLink = try? c.decodeIfPresent(String.self, forKey: .deepLink)
    t = try? c.decodeIfPresent(Double.self, forKey: .t)
    type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? MentionRef.type(of: ref)
  }

  public var range: NSRange { NSRange(location: offset, length: length) }
  /// What the token reads in the text.
  public var token: String { "@" + label }
  /// Where a click goes: the server's link, else one made from the ref (a message not sent yet).
  public var link: String? { deepLink ?? MentionRef.deepLink(ref: ref, t: t) }

  /// The send body's form.
  public var sendJSON: [String: Any] {
    var j: [String: Any] = ["ref": ref, "label": label, "offset": offset, "length": length]
    if let t { j["t"] = t }
    return j
  }

  public func shifted(by d: Int) -> Mention { var m = self; m.offset += d; return m }
}

/// The search's refs ("person:p_1", "meeting:rec_1", "note:Projects/X.md", …): their type and deep link.
public enum MentionRef {
  public static let types = ["person", "meeting", "chat", "file", "note", "folder", "inbox"]

  public static func type(of ref: String) -> String { ref.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "" }

  public static func deepLink(ref: String, t: Double? = nil) -> String? {
    guard let colon = ref.firstIndex(of: ":") else { return nil }
    let kind = String(ref[..<colon]), id = String(ref[ref.index(after: colon)...])
    guard !id.isEmpty else { return nil }
    func enc(_ s: String) -> String {
      var allowed = CharacterSet.alphanumerics
      allowed.insert(charactersIn: "-._~")
      return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
    func path(_ p: String) -> String { p.split(separator: "/", omittingEmptySubsequences: false).map { enc(String($0)) }.joined(separator: "/") }
    switch kind {
    case "person": return id.hasPrefix("note/") ? "suslik://note/" + path(String(id.dropFirst(5))) : "suslik://person/" + enc(id)
    case "meeting": return "suslik://meeting/" + enc(id) + (t.map { "?t=\(Int($0))" } ?? "")
    case "chat": return "suslik://chat/" + id
    case "file": return "suslik://file/" + enc(id)
    case "note": return "suslik://note/" + path(id)
    case "workspace": return "suslik://workspace/" + path(id)
    case "folder": return "suslik://folder/" + id
    case "inbox": return "suslik://inbox/" + enc(id)
    default: return nil
    }
  }
}

// MARK: the picker's answers

/// One row of the @ picker (GET /api/v1/mentions): a search result plus what to insert.
public struct MentionItem: Hashable, Sendable, Identifiable {
  public var find: FindItem
  /// What goes after "@" (a meeting with a moment: its title; `t` is set).
  public var label: String
  public var t: Double?
  /// Why it was suggested without a query: "chat" (this chat), "recent" (mentioned lately).
  public var context: String?
  public var id: String { find.ref + (t.map { "@\(Int($0))" } ?? "") }
  public var type: String { find.type }
  public var ref: String { find.ref }

  public init(find: FindItem, label: String? = nil, t: Double? = nil, context: String? = nil) {
    self.find = find; self.label = MentionText.cleanLabel(label ?? find.title); self.t = t; self.context = context
  }

  init(_ j: J) {
    let f = FindItem(j)
    self.init(find: f, label: j["label"].str ?? f.title, t: j["t"].double, context: j["context"].str)
  }
}

public struct MentionResults: Hashable, Sendable {
  /// The query without a typed type prefix ("meeting:"), and the type in force.
  public var text: String
  public var type: String?
  public var types: [String]
  public var items: [MentionItem]

  public init(text: String = "", type: String? = nil, types: [String] = MentionRef.types, items: [MentionItem] = []) {
    self.text = text; self.type = type; self.types = types; self.items = items
  }

  static func parse(_ j: J) -> MentionResults {
    let types = j["types"].array.compactMap(\.str)
    return MentionResults(text: j["query"]["text"].string, type: j["query"]["type"].str,
                          types: types.isEmpty ? MentionRef.types : types, items: j["items"].array.map(MentionItem.init))
  }
}

public extension SectionsBackend {
  /// GET /api/v1/mentions: what "@" + [q] can mention, best first; [chatId] ranks this chat's things higher.
  func mentions(_ q: String, type: String? = nil, chatId: Int64? = nil, limit: Int = 8) async throws -> MentionResults {
    var query = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "limit", value: String(limit))]
    if let type { query.append(URLQueryItem(name: "type", value: type)) }
    if let chatId { query.append(URLQueryItem(name: "chatId", value: String(chatId))) }
    return MentionResults.parse(try J.parse(try await sectionsData("GET", "api/v1/mentions", query: query, body: nil)))
  }
}

/// A leading type prefix of the query ("meeting:", "m:", "встр:"), as the gateway reads it (src/mentions.js): the type's
/// id, or the start of the type's own name as the picker's chips show it in one of the app's languages ("Meetings",
/// "Встречи"), when no other type's name starts so.
public enum MentionQuery {
  /// The chips' names of the types: the keys of the app's strings (Localizable.xcstrings), as MentionPicker shows them.
  public static let titleKeys: [String: String] = ["person": "People", "meeting": "Meetings", "chat": "Chats", "file": "Files",
                                                   "note": "Notes", "folder": "Folders", "inbox": "Inbox"]

  /// Each type's names in every language the app has strings for (its .lproj folders), nothing else.
  public static let names: [String: [String]] = {
    let bundles = Bundle.main.localizations.compactMap { Bundle.main.path(forResource: $0, ofType: "lproj").flatMap(Bundle.init(path:)) }
    return titleKeys.mapValues { key in
      var all = [key]
      for b in bundles {
        let s = b.localizedString(forKey: key, value: key, table: nil)
        if !all.contains(s) { all.append(s) }
      }
      return all
    }
  }()

  /// The type `head` names, or nil: a type id, else the type whose name alone starts with it.
  public static func type(_ head: String, names: [String: [String]] = names) -> String? {
    let w = head.trimmingCharacters(in: .whitespaces).lowercased()
    guard !w.isEmpty else { return nil }
    if MentionRef.types.contains(w) { return w }
    let hits = Set(names.filter { $0.value.contains { $0.lowercased().hasPrefix(w) } }.keys)
    return hits.count == 1 ? hits.first : nil
  }

  public static func split(_ q: String, names: [String: [String]] = names) -> (type: String?, text: String) {
    guard let colon = q.firstIndex(of: ":") else { return (nil, q) }
    let head = q[..<colon].trimmingCharacters(in: .whitespaces)
    guard !head.isEmpty, head.allSatisfy(\.isLetter), let t = type(head, names: names) else { return (nil, q) }
    return (t, String(q[q.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
  }
}

// MARK: typing "@"

public enum MentionTrigger {
  /// An "@" being typed: where it is and the query after it (to the caret).
  public struct Match: Hashable, Sendable {
    public var at: Int
    public var query: String
    /// The range from "@" to the caret: what an inserted mention replaces.
    public var range: NSRange
  }

  static let opening: Set<UInt16> = Set("([{«\"'“„‘‹—–-".utf16)
  static let maxQuery = 60

  /// The "@…" the caret is at the end of, when it should open the picker: "@" at the start or after a space or an
  /// opening mark (not inside a word, an e-mail address or code), no newline, no two spaces in a row, not a token's own.
  public static func active(in text: String, caret: Int, tokens: [NSRange] = []) -> Match? {
    let u = Array(text.utf16)
    guard caret > 0, caret <= u.count else { return nil }
    var i = caret - 1
    var at: Int?
    while i >= 0, caret - i <= maxQuery + 1 {
      let c = u[i]
      if c == 0x0A || c == 0x0D { return nil }
      if c == 0x40 { at = i; break }
      i -= 1
    }
    guard let a = at else { return nil }
    if tokens.contains(where: { a >= $0.location && a < $0.location + $0.length }) { return nil }
    if tokens.contains(where: { $0.location > a && $0.location < caret }) { return nil }
    if a > 0 {
      let p = u[a - 1]
      let isSpace = Unicode.Scalar(p).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
      guard isSpace || opening.contains(p) else { return nil }
    }
    // Inside `code` or a ``` fence: an odd number of backticks before it.
    if u[..<a].filter({ $0 == 0x60 }).count % 2 == 1 { return nil }
    let q = Array(u[(a + 1)..<caret])
    if let first = q.first, first == 0x20 || first == 0x09 { return nil }
    if q.contains(0x40) { return nil }
    if zip(q, q.dropFirst()).contains(where: { $0 == 0x20 && $1 == 0x20 }) { return nil }
    let query = String(utf16CodeUnits: q, count: q.count)
    return Match(at: a, query: query, range: NSRange(location: a, length: caret - a))
  }
}

// MARK: the composer's tokens

public extension NSAttributedString.Key {
  /// A mention token in the composer (a MentionToken).
  static let suslikMention = NSAttributedString.Key("suslik.mention")
}

/// The value of `.suslikMention` over a token's characters. Each token is its own object: two tokens side by side stay two.
public final class MentionToken: NSObject, @unchecked Sendable {
  public let ref: String
  public let label: String
  public let type: String
  public let t: Double?
  public let uid = UUID()

  public init(ref: String, label: String, type: String? = nil, t: Double? = nil) {
    self.ref = ref; self.label = label; self.type = type ?? MentionRef.type(of: ref); self.t = t
  }

  public convenience init(_ item: MentionItem) { self.init(ref: item.ref, label: item.label, type: item.type, t: item.t) }
  public convenience init(_ m: Mention) { self.init(ref: m.ref, label: m.label, type: m.type, t: m.t) }

  public override func isEqual(_ object: Any?) -> Bool { (object as? MentionToken)?.uid == uid }
  public override var hash: Int { uid.hashValue }
  public var token: String { "@" + label }
}

/// Mention text in, mention text out: checks, Markdown for drawing, the composer's attributed text and back.
public enum MentionText {
  /// A label on one line, at most 120 characters.
  public static func cleanLabel(_ s: String) -> String {
    let one = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespaces)
    return String(one.prefix(120))
  }

  /// The mentions whose range is inside [text] and reads "@label" (or the label), in order, without overlaps.
  public static func valid(_ mentions: [Mention], in text: String) -> [Mention] {
    let ns = text as NSString
    var out: [Mention] = []
    var end = 0
    for m in mentions.sorted(by: { $0.offset < $1.offset }) {
      guard m.offset >= end, m.length > 0, m.offset + m.length <= ns.length else { continue }
      let s = ns.substring(with: m.range)
      guard s == m.token || s == m.label else { continue }
      out.append(m)
      end = m.offset + m.length
    }
    return out
  }

  static func escape(_ s: String) -> String {
    var out = ""
    for c in s {
      if "\\[]*_`~<>".contains(c) { out.append("\\") }
      out.append(c)
    }
    return out
  }

  /// [text] with each valid mention made a Markdown link to where it goes (drawn as a link that opens it); ranges that
  /// do not match the text stay plain.
  public static func markdown(_ text: String, mentions: [Mention]) -> String {
    let ok = valid(mentions, in: text)
    guard !ok.isEmpty else { return text }
    let ns = text as NSString
    var out = ""
    var at = 0
    for m in ok {
      guard let link = m.link else { continue }
      out += ns.substring(with: NSRange(location: at, length: m.offset - at))
      let url = link.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
      out += "[" + escape(ns.substring(with: m.range)) + "](" + url + ")"
      at = m.offset + m.length
    }
    out += ns.substring(from: at)
    return out
  }

  /// The links of [mentions] as drawn (to style those runs as mentions).
  public static func links(_ mentions: [Mention], in text: String) -> Set<String> {
    Set(valid(mentions, in: text).compactMap { $0.link?.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29") })
  }

  /// Leading and trailing white space off, the mentions moved with the text.
  public static func trimmed(_ text: String, mentions: [Mention]) -> (text: String, mentions: [Mention]) {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, !mentions.isEmpty else { return (t, []) }
    let lead = (text as NSString).range(of: t).location
    guard lead != NSNotFound else { return (t, []) }
    return (t, valid(mentions.map { $0.shifted(by: -lead) }, in: t))
  }

  /// [mentions] of [old] carried over an edit that made [new], in a field that has no tokens of its own (the iPhone's):
  /// one before the changed part keeps its place, one after it moves by the change's length, one the change touched is
  /// dropped (its "@label" is no longer whole).
  public static func followed(_ mentions: [Mention], from old: String, to new: String) -> [Mention] {
    guard !mentions.isEmpty, old != new else { return mentions }
    let a = Array(old.utf16), b = Array(new.utf16)
    var head = 0
    while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
    var tail = 0
    while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
    let changedEnd = a.count - tail
    let delta = b.count - a.count
    let kept = mentions.compactMap { m -> Mention? in
      if m.offset + m.length <= head { return m }
      if m.offset >= changedEnd { return m.shifted(by: delta) }
      return nil
    }
    return valid(kept, in: new)
  }

  /// [mentions] of [note] where it ends [display] (the comments' message: the list, then his note).
  public static func moved(_ mentions: [Mention], note: String, into display: String) -> [Mention] {
    guard !mentions.isEmpty, display.hasSuffix(note) else { return [] }
    let d = (display as NSString).length - (note as NSString).length
    return valid(mentions.map { $0.shifted(by: d) }, in: display)
  }

  /// The composer's text: [text] with a token over each valid mention.
  public static func attributed(_ text: String, mentions: [Mention], attributes: [NSAttributedString.Key: Any] = [:]) -> NSMutableAttributedString {
    let s = NSMutableAttributedString(string: text, attributes: attributes)
    for m in valid(mentions, in: text) { s.addAttribute(.suslikMention, value: MentionToken(m), range: m.range) }
    return s
  }

  /// The composer's text back: the string, and a mention for every token that still reads "@label".
  public static func serialize(_ s: NSAttributedString) -> (text: String, mentions: [Mention]) {
    var out: [Mention] = []
    let ns = s.string as NSString
    s.enumerateAttribute(.suslikMention, in: NSRange(location: 0, length: s.length)) { v, r, _ in
      guard let tok = v as? MentionToken, ns.substring(with: r) == tok.token else { return }
      out.append(Mention(type: tok.type, ref: tok.ref, label: tok.label, offset: r.location, length: r.length, t: tok.t))
    }
    return (s.string, out)
  }

  /// The tokens' ranges in the composer's text.
  public static func tokenRanges(_ s: NSAttributedString) -> [NSRange] {
    var out: [NSRange] = []
    s.enumerateAttribute(.suslikMention, in: NSRange(location: 0, length: s.length)) { v, r, _ in if v is MentionToken { out.append(r) } }
    return out
  }
}

/// Editing around tokens: a token is one piece (the caret steps over it, one Backspace removes all of it).
public enum MentionEdit {
  /// The range an edit really changes: one that cuts into a token takes the whole token.
  public static func expanded(_ range: NSRange, tokens: [NSRange]) -> NSRange {
    var lo = range.location, hi = range.location + range.length
    for t in tokens {
      let te = t.location + t.length
      if range.length == 0 {
        // Typing inside a token (only possible programmatically): the whole token goes.
        if lo > t.location && lo < te { lo = min(lo, t.location); hi = max(hi, te) }
      } else if lo < te && hi > t.location {
        lo = min(lo, t.location); hi = max(hi, te)
      }
    }
    return NSRange(location: lo, length: hi - lo)
  }

  /// A new caret or selection that falls inside a token moves to its edge (in the direction it moved).
  public static func snapped(_ new: NSRange, from old: NSRange, tokens: [NSRange]) -> NSRange {
    func inside(_ p: Int) -> NSRange? { tokens.first { p > $0.location && p < $0.location + $0.length } }
    if new.length == 0 {
      guard let t = inside(new.location) else { return new }
      let forward = new.location >= old.location + old.length || new.location > old.location
      return NSRange(location: forward ? t.location + t.length : t.location, length: 0)
    }
    var lo = new.location, hi = new.location + new.length
    if let t = inside(lo) { lo = t.location }
    if let t = inside(hi) { hi = t.location + t.length }
    return NSRange(location: lo, length: hi - lo)
  }
}

// MARK: the picker

/// The @ picker's state: type-ahead with a short debounce, stale answers dropped, ↑/↓ wrapping over the rows, Tab
/// through the types. No AppKit: unit-tested.
@MainActor @Observable
public final class MentionPickerModel {
  public typealias Search = @Sendable (_ q: String, _ type: String?, _ chatId: Int64?) async throws -> MentionResults

  /// The query after "@"; nil while closed.
  public private(set) var query: String?
  /// The type chosen with Tab or a chip (nil: all).
  public private(set) var type: String?
  public private(set) var results: MentionResults?
  /// The query and type `results` answer.
  public private(set) var answered: String?
  public private(set) var loading = false
  public private(set) var error: String?
  public var selected = 0
  public var chatId: Int64?

  @ObservationIgnored let search: Search
  @ObservationIgnored let sleep: @Sendable (UInt64) async throws -> Void
  @ObservationIgnored public var debounce: UInt64 = 90_000_000
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var generation = 0

  public init(search: @escaping Search, sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
    self.search = search; self.sleep = sleep
  }

  public convenience init(backend: SectionsBackend) {
    self.init(search: { q, type, chatId in try await backend.mentions(q, type: type, chatId: chatId) })
  }

  public var isOpen: Bool { query != nil }
  public var items: [MentionItem] { results?.items ?? [] }
  public var types: [String] { results?.types ?? MentionRef.types }
  /// The chip lit: a typed prefix ("meeting:"), else the one chosen.
  public var shownType: String? { (answered == key ? results?.type : nil) ?? MentionQuery.split(query ?? "").type ?? type }
  public var selectedItem: MentionItem? { items.indices.contains(selected) ? items[selected] : nil }

  private var key: String { "\(type ?? "")|\(query ?? "")" }

  /// Nothing for a query that ends in a space: the picker goes away (he is writing on).
  public var givesUp: Bool {
    guard let q = query, q.hasSuffix(" "), !loading, answered == key else { return false }
    return items.isEmpty
  }

  /// "@" typed, or the query changed.
  public func update(query q: String) {
    guard q != query else { return }
    if query == nil { type = nil; results = nil; answered = nil }
    query = q
    schedule()
  }

  public func setType(_ t: String?) {
    guard t != type else { return }
    type = t
    selected = 0
    schedule()
  }

  /// Tab / Shift-Tab: the next or previous type, all included.
  public func cycleType(_ d: Int) {
    let all: [String?] = [nil] + types.map { Optional($0) }
    let cur = all.firstIndex(of: shownType) ?? 0
    setType(all[(cur + d + all.count) % all.count])
  }

  public func close() {
    task?.cancel()
    generation += 1
    query = nil; type = nil; results = nil; answered = nil; loading = false; selected = 0; error = nil
  }

  /// ↑ / ↓, wrapping.
  public func move(_ d: Int) {
    guard !items.isEmpty else { return }
    selected = (selected + d + items.count) % items.count
  }

  private func schedule() {
    task?.cancel()
    generation += 1
    let gen = generation, k = key, q = query ?? "", t = type, chat = chatId
    loading = true; error = nil
    task = Task { [weak self, debounce, sleep, search] in
      do {
        try await sleep(debounce)
        try Task.checkCancellation()
        let r = try await search(q, t, chat)
        try Task.checkCancellation()
        self?.take(r, key: k, gen: gen)
      } catch is CancellationError {
      } catch {
        guard let self, gen == self.generation else { return }
        self.loading = false
        self.error = PlainReason.of(error)
      }
    }
  }

  private func take(_ r: MentionResults, key k: String, gen: Int) {
    guard gen == generation, k == key else { return }
    let keep = selectedItem?.id
    results = r; answered = k; loading = false
    selected = keep.flatMap { id in r.items.firstIndex { $0.id == id } } ?? 0
  }

  /// Waits for the request in flight (tests).
  public func settle() async { await task?.value }
}

/// Where the @ picker goes over the composer: its left edge a little before the "@", never past the composer's edges.
public enum MentionPlacement {
  /// As wide as it likes, or as the composer when that is narrower.
  public static func width(within composer: CGFloat, preferred: CGFloat) -> CGFloat {
    guard composer > 0 else { return preferred }
    return min(preferred, composer)
  }

  /// The picker's left edge in the composer: 12 points before the "@" (the row icons then sit under it), clamped so
  /// the whole picker stays over the composer.
  public static func x(anchor: CGFloat, pickerWidth: CGFloat, within composer: CGFloat) -> CGFloat {
    let room = max(0, composer - pickerWidth)
    return min(max(0, anchor - 12), room)
  }
}
