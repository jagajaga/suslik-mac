import Foundation

// feature: search.universal
/// The demo's `GET /api/v1/find`: the demo's chats, messages, folders and files, a few people, meetings (with their
/// summaries and transcript moments), notes, inbox items and the app's actions, searched the way the gateway does it in
/// small: prefix on the last word, typos, Cyrillic⇄Latin spelling, the wrong keyboard layout, from:/in:/type:/has:file
/// and -word, answered in the gateway's JSON so the app's parsing is the real one.
struct DemoFind {
  struct Doc {
    var type: String, kind: String, ref: String, title: String, subtitle: String?, body: String, link: String, at: Double?
    var keys: String = ""
    var extra: [String: Any] = [:]
    var people: [String] = []
    var folder: Int64?
    var hasFile = false
    /// A meeting's transcript lines (seconds, text): a matching one is the item's `moment`.
    var lines: [(Double, String)] = []
  }

  static let titles = ["person": "People", "folder": "Folders", "chat": "Chats", "meeting": "Meetings", "file": "Files", "note": "Notes",
                       "inbox": "Inbox", "message": "Messages", "action": "Actions"]
  static let prior: [String: Double] = ["person": 1.5, "folder": 1.4, "chat": 1.3, "action": 1.2, "meeting": 1.1, "note": 1, "file": 1, "inbox": 0.9, "message": 0.7]

  // MARK: words

  static func words(_ s: String) -> [(word: String, range: Range<Int>)] {
    var out: [(String, Range<Int>)] = []
    let u = Array(s.utf16)
    var i = 0
    func isWord(_ c: UInt16) -> Bool {
      guard let sc = Unicode.Scalar(c) else { return true }  // surrogate halves: part of a word
      return CharacterSet.alphanumerics.contains(sc)
    }
    while i < u.count {
      guard isWord(u[i]) else { i += 1; continue }
      var j = i
      while j < u.count, isWord(u[j]) { j += 1 }
      out.append((String(utf16CodeUnits: Array(u[i..<j]), count: j - i).lowercased(), i..<j))
      i = j
    }
    return out
  }

  /// Unicode's ways of writing a Cyrillic word in Latin letters (ICU's "Russian-Latin/BGN": "zhenya"; "Any-Latin":
  /// "elena"), its letters and digits only, lower case: the gateway's search matches either spelling.
  static let spellings: [StringTransform] = [StringTransform("Russian-Latin/BGN; Any-Latin; Latin-ASCII"), StringTransform("Any-Latin; Latin-ASCII")]
  static func latin(_ w: String) -> [String] {
    var out: [String] = []
    for t in spellings {
      guard let l = w.applyingTransform(t, reverse: false) else { continue }
      let clean = String(l.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
      if !out.contains(clean) { out.append(clean) }
    }
    return out
  }

  /// Whether `term` spells `word` (or, as the last word, its start) in the other script.
  static func sameSpelling(_ term: String, _ word: String, last: Bool) -> Bool {
    let ts = latin(term), ws = latin(word)
    if ts == [term] && ws == [word] { return false }
    return ts.contains { tl in ws.contains { wl in tl == wl || (last && tl.count >= 3 && wl.hasPrefix(tl)) } }
  }

  /// Whether one of `name`'s spellings contains one of `part`'s.
  static func spelledIn(_ name: String, _ part: String) -> Bool {
    let ps = latin(part)
    return latin(name).contains { n in ps.contains { n.contains($0) } }
  }

  static func distance(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b)
    if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
    var prev = Array(0...b.count)
    for i in 1...a.count {
      var cur = [i] + Array(repeating: 0, count: b.count)
      for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
      prev = cur
    }
    return prev[b.count]
  }

  /// How a query term matches a word of the text: nil, or why ("exact", "prefix", "stem", "typo", "translit", "layout").
  /// `swapped`: the term as the same keys type it in the user's other keyboard layouts (KeyboardLayouts.swaps).
  static func match(_ term: String, _ word: String, last: Bool, swapped: [String] = []) -> String? {
    if word == term { return "exact" }
    if last, term.count >= 2, word.hasPrefix(term) { return "prefix" }
    if term.count >= 4, word.count > term.count, word.hasPrefix(String(term.prefix(max(4, term.count - 2)))),
       word.count - term.count <= 3, term.unicodeScalars.first.map({ $0.value > 0x400 }) == true { return "stem" }
    if sameSpelling(term, word, last: last) { return "translit" }
    if swapped.contains(where: { word == $0 || (last && $0.count >= 3 && word.hasPrefix($0)) }) { return "layout" }
    let n = term.count
    let allowed = n >= 9 ? 2 : n >= 5 ? 1 : 0
    if allowed > 0, abs(word.count - n) <= allowed, distance(term, word) <= allowed { return "typo" }
    return nil
  }

  // MARK: the query

  struct Parsed {
    var terms: [String] = [], exclude: [String] = [], types: [String] = [], people: [String] = [], folders: [String] = []
    var phrases: [String] = []
    var hasFile = false
    var chips: [[String: Any]] = []
  }

  static func parse(_ q: String) -> Parsed {
    var p = Parsed()
    var tokens: [String] = []
    var cur = "", quoted = false
    for c in q {
      if c == "\"" { quoted.toggle(); cur.append(c); continue }
      if c == " " && !quoted { if !cur.isEmpty { tokens.append(cur) }; cur = "" } else { cur.append(c) }
    }
    if !cur.isEmpty { tokens.append(cur) }
    for t in tokens {
      let low = t.lowercased()
      func value(_ prefix: String) -> String { String(t.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
      if low.hasPrefix("from:") || low.hasPrefix("with:") {
        let v = value(low.hasPrefix("from:") ? "from:" : "with:"); p.people.append(v.lowercased()); p.chips.append(["kind": "person", "value": v, "raw": t])
      } else if low.hasPrefix("in:") {
        let v = value("in:"); p.folders.append(v.lowercased()); p.chips.append(["kind": "folder", "value": v, "raw": t])
      } else if low.hasPrefix("type:") {
        let v = value("type:"); p.types += v.lowercased().split(separator: ",").map(String.init); p.chips.append(["kind": "type", "value": v, "raw": t])
      } else if low == "has:file" {
        p.hasFile = true; p.chips.append(["kind": "has", "value": "file", "raw": t])
      } else if low.hasPrefix("after:") || low.hasPrefix("before:") {
        let k = low.hasPrefix("after:") ? "after" : "before"; p.chips.append(["kind": k, "value": value(k + ":"), "raw": t])
      } else if t.hasPrefix("-"), t.count > 1 {
        p.exclude.append(String(low.dropFirst()))
      } else if t.hasPrefix("\""), t.hasSuffix("\""), t.count > 2 {
        let v = String(t.dropFirst().dropLast()); p.phrases.append(v.lowercased()); p.terms += words(v).map(\.word)
      } else {
        p.terms += words(t).map(\.word)
      }
    }
    return p
  }

  // MARK: searching

  let docs: [Doc]
  var frecency: [String: Int] = [:]
  /// The keyboard layouts a wrong-layout query is read back through.
  let keyboard: KeyboardLayouts

  func answer(_ q: String, types: [String], limit: Int?, cursor: String?) -> [String: Any] {
    let parsed = DemoFind.parse(q)
    let wanted = Set(types.isEmpty ? parsed.types : types)
    let single = wanted.count == 1
    let perGroup = min(50, max(1, limit ?? (single ? 20 : 5)))
    let offset = single ? (cursor.flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) }.flatMap(Int.init) ?? 0) : 0
    var expansions: [String: [(String, String)]] = [:]
    var scored: [(Doc, Double, [String: Any])] = []

    for d in docs {
      if !wanted.isEmpty, !wanted.contains(d.type) { continue }
      if parsed.hasFile, !d.hasFile { continue }
      if !parsed.people.isEmpty, !parsed.people.allSatisfy({ p in d.people.contains { $0.lowercased().contains(p) || DemoFind.spelledIn($0.lowercased(), p) } }) { continue }
      if !parsed.folders.isEmpty {
        guard let f = d.folder, let name = docs.first(where: { $0.type == "folder" && $0.extra["folderId"] as? Int64 == f })?.title.lowercased(),
              parsed.folders.allSatisfy({ name.contains($0) }) else { continue }
      }
      let hay = (d.title + " " + d.body + " " + d.keys).lowercased()
      if parsed.exclude.contains(where: { hay.contains($0) }) { continue }
      if !parsed.phrases.allSatisfy({ hay.contains($0) }) { continue }
      let titleWords = DemoFind.words(d.title), bodyWords = DemoFind.words(d.body), keyWords = DemoFind.words(d.keys)
      var why = Set<String>()
      var titleSpans: [Range<Int>] = [], bodySpans: [Range<Int>] = []
      var score = 0.0
      var ok = true
      var momentAt: (Double, String, [Range<Int>])?
      for (i, term) in parsed.terms.enumerated() {
        let last = i == parsed.terms.count - 1
        let swapped = keyboard.swaps(term)
        var hit = false
        func check(_ list: [(word: String, range: Range<Int>)], _ spans: inout [Range<Int>], weight: Double) {
          for w in list {
            guard let how = DemoFind.match(term, w.word, last: last, swapped: swapped) else { continue }
            hit = true; spans.append(w.range); score += weight * (how == "exact" ? 1 : how == "prefix" ? 0.8 : 0.6)
            if how != "exact" {
              why.insert(how)
              if how != "prefix", !(expansions[term] ?? []).contains(where: { $0.0 == w.word }) { expansions[term, default: []].append((w.word, how)) }
            }
          }
        }
        check(titleWords, &titleSpans, weight: 3)
        check(bodyWords, &bodySpans, weight: 1)
        if !hit { var none: [Range<Int>] = []; check(keyWords, &none, weight: 1); if hit { why.insert("alias") } }
        for (t, text) in d.lines {
          var spans: [Range<Int>] = []
          for w in DemoFind.words(text) where DemoFind.match(term, w.word, last: last, swapped: swapped) != nil { spans.append(w.range) }
          if !spans.isEmpty {
            hit = true; score += 0.5
            if momentAt == nil { momentAt = (t, text, spans) }
          }
        }
        if !hit { ok = false; break }
      }
      if !ok { continue }
      if parsed.terms.isEmpty && parsed.chips.isEmpty { continue }
      if parsed.terms.isEmpty { score = 1 }
      if !titleSpans.isEmpty { why.insert("title") }
      score *= DemoFind.prior[d.type] ?? 1
      score *= 1 + Double(frecency[d.ref] ?? 0)
      var item: [String: Any] = ["type": d.type, "kind": d.kind, "ref": d.ref, "title": d.title, "why": Array(why).sorted(), "deepLink": d.link,
                                 "score": (score * 1000).rounded() / 1000, "titleHighlights": titleSpans.map { [$0.lowerBound, $0.upperBound] }]
      item["subtitle"] = d.subtitle
      item["at"] = d.at
      // The snippet: the body around the first match.
      let (snippet, spans) = DemoFind.snippet(d.body, bodySpans)
      item["snippet"] = snippet
      item["highlights"] = spans.map { [$0.lowerBound, $0.upperBound] }
      for (k, v) in d.extra { item[k] = v }
      if let m = momentAt {
        let (s, h) = DemoFind.snippet(m.1, m.2)
        item["moment"] = ["t": m.0, "snippet": s, "highlights": h.map { [$0.lowerBound, $0.upperBound] }]
      }
      scored.append((d, score, item))
    }
    // Ties by ref: the same order every time, or pages would overlap.
    scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.ref < $1.0.ref }

    var groups: [[String: Any]] = []
    var best: [String: Double] = [:]
    for type in DemoFind.titles.keys {
      let xs = scored.filter { $0.0.type == type }
      let page = Array(xs.dropFirst(offset).prefix(perGroup))
      guard !page.isEmpty else { continue }
      let more = xs.count > offset + perGroup
      best[type] = page[0].1
      groups.append(["type": type, "title": DemoFind.titles[type]!, "total": xs.count, "items": page.map(\.2), "more": more,
                     "cursor": more ? Data(String(offset + perGroup).utf8).base64EncodedString() : NSNull()])
    }
    groups.sort {
      let (a, b) = ($0["type"] as! String, $1["type"] as! String)
      return best[a]! != best[b]! ? best[a]! > best[b]! : a < b
    }
    let top: Any = (groups.first?["items"] as? [[String: Any]])?.first ?? NSNull()
    return [
      "query": ["text": q, "terms": parsed.terms,
                "expansions": parsed.terms.map { t in ["term": t, "forms": (expansions[t] ?? []).map { ["word": $0.0, "why": $0.1] }] },
                "filters": ["types": parsed.types, "hasFile": parsed.hasFile, "phrases": parsed.phrases, "exclude": parsed.exclude, "chips": parsed.chips]],
      "groups": groups, "topHit": top, "tookMs": 1.2,
    ]
  }

  /// Up to ~140 characters of [body] around the first span, the spans moved with it (UTF-16 offsets).
  static func snippet(_ body: String, _ spans: [Range<Int>]) -> (String, [Range<Int>]) {
    let u = Array(body.utf16)
    guard u.count > 140 else { return (body, spans) }
    let first = spans.map(\.lowerBound).min() ?? 0
    var start = max(0, first - 40)
    while start > 0, start < u.count, UTF16.isTrailSurrogate(u[start]) { start -= 1 }
    var end = min(u.count, start + 140)
    while end < u.count, UTF16.isTrailSurrogate(u[end]) { end += 1 }
    let lead = start > 0 ? "…" : "", tail = end < u.count ? "…" : ""
    let text = lead + String(utf16CodeUnits: Array(u[start..<end]), count: end - start) + tail
    let shift = lead.utf16.count - start
    let moved = spans.compactMap { r -> Range<Int>? in
      guard r.lowerBound >= start, r.upperBound <= end else { return nil }
      return (r.lowerBound + shift)..<(r.upperBound + shift)
    }
    return (text, moved)
  }
}

extension DemoFind {
  /// The demo's things to find.
  static func corpus(chats: [Chat], messages: [Int64: [Message]], folders: [Folder], now: Date) -> [Doc] {
    let t = now.timeIntervalSince1970
    var docs: [Doc] = []
    func folderOf(_ chat: Int64) -> Int64? { folders.first { $0.chatIds.contains(chat) }?.id }
    for f in folders {
      docs.append(Doc(type: "folder", kind: "folder", ref: "folder:\(f.id)", title: f.title, subtitle: EnglishCount.of(f.chatIds.count, "chat"), body: "",
                      link: "suslik://folder/\(f.id)", at: nil, extra: ["emoji": f.emoji, "folderId": f.id]))
    }
    for c in chats {
      var d = Doc(type: "chat", kind: "chat", ref: "chat:\(c.id)", title: c.displayTitle, subtitle: nil,
                  body: c.lastMessage.map { Markdown.plain($0.text) } ?? "", link: "suslik://chat/\(c.id)", at: c.updatedAt,
                  extra: ["chatId": c.id, "emoji": c.avatar.emoji])
      d.folder = folderOf(c.id)
      docs.append(d)
      for m in messages[c.id] ?? [] where m.id > 0 {
        var md = Doc(type: "message", kind: "message", ref: "message:\(c.id):\(m.id)", title: c.displayTitle, subtitle: m.fromBot ? "Суслик" : "You",
                     body: Markdown.plain(m.text).replacingOccurrences(of: "\n", with: " "), link: "suslik://chat/\(c.id)?message=\(m.id)",
                     at: m.date, extra: ["chatId": c.id, "messageId": m.id])
        md.folder = folderOf(c.id)
        md.hasFile = !m.attachments.isEmpty
        if c.id == 101 { md.people = ["Marcus Fairweather", "Jan Novak"] }
        docs.append(md)
        for a in m.attachments {
          // As the gateway: a text file is found by what it says too (feature: files.sort_search).
          let text = a.mimeType.hasPrefix("text/") ? String(decoding: DemoFiles.data(a.fileId), as: UTF8.self).replacingOccurrences(of: "\n", with: " ") : ""
          var fd = Doc(type: "file", kind: "file", ref: "file:\(a.fileId):\(c.id):\(m.id)", title: a.name, subtitle: a.mimeType, body: text, link: "suslik://file/\(a.fileId)",
                       at: m.date, extra: ["chatId": c.id, "fileId": a.fileId, "mime": a.mimeType, "size": a.size, "messageId": m.id, "chatTitle": c.displayTitle])
          fd.hasFile = true
          fd.folder = folderOf(c.id)
          docs.append(fd)
        }
      }
    }
    let people: [(String, String, String, String)] = [
      ("p_marcus", "Marcus Fairweather", "Маркус Фэрвезер Marc Марк", "Part 1, the sample"),
      ("p_jan", "Jan Novak", "Ян Новак", "Part 2, joins before March"),
      ("v_anna", "Anna Petrova", "Анна Петрова", "Kick-off meeting"),
      ("v_ravi", "Ravi Kapoor", "Рави", "Meeting 2"),
      ("v_bea", "Bea Lindholm", "Беа", "Meeting 2"),
    ]
    for (id, name, keys, about) in people {
      var d = Doc(type: "person", kind: "person", ref: "person:\(id)", title: name, subtitle: about, body: "", link: "suslik://person/\(id)", at: nil,
                  keys: keys, extra: ["personId": id])
      d.people = [name]
      docs.append(d)
    }
    let meetings: [(String, String, String, [String], Double, [String])] = [
      ("rec_coffee", "Coffee with Jan", "Jan is in for the sample if it starts before March; he wants to own part 2.", ["Jan Novak"], 86_400,
       ["Thanks for coming over. So, item 1: are you in?", "If it starts before March, yes. After that I've promised the semester.",
        "March works. Marcus wants option A for the sample.", "Good. Then I'd like to own part 2: the checks, the reports."]),
      ("rec_pitch", "Meeting 2", "Ravi and Bea went through item 1 and want the numbers from the sample before the next step.",
       ["Ravi Kapoor", "Bea Lindholm"], 172_800,
       ["Walk us through item 1. Who is it for?", "Everyone on the list, in two groups.",
        "We'd want those numbers before the next step. I can bring two more people."]),
      ("rec_kickoff", "Kick-off meeting", "Item 1 needs a new foundation; Marcus drafts list 1, Anna checks the deadlines.",
       ["Marcus Fairweather", "Jan Novak", "Anna Petrova"], 432_000,
       ["Let's start with item 1, it needs a new foundation.", "I'll draft list 1 by Friday.",
        "The deadline is in January, so we need the first result in December."]),
    ]
    for (id, title, summary, who, ago, lines) in meetings {
      var d = Doc(type: "meeting", kind: "meeting", ref: "meeting:\(id)", title: title, subtitle: who.joined(separator: ", "), body: summary,
                  link: "suslik://meeting/\(id)", at: t - ago, extra: ["meetingId": id])
      d.people = who
      d.lines = lines.enumerated().map { (Double(42 + $0.offset * 73), $0.element) }
      docs.append(d)
    }
    let notes: [(String, String)] = [
      ("Projects/Notes on item 1.md", "Notes on item 1: a list of items, who works on them, and the numbers from the sample."),
      ("People/Marcus Fairweather.md", "Marcus: part 1, option A. Birthday tomorrow; last year a book."),
      ("Travel/Golvik.md", "The harbour, Harbour Lofts, the funicular early in the morning, fish soup at the market."),
    ]
    for (path, body) in notes {
      let dir = path.split(separator: "/").dropLast().joined(separator: "/")
      docs.append(Doc(type: "note", kind: "note", ref: "note:\(path)", title: NoteRow.fileTitle(path), subtitle: dir, body: body,
                      link: SuslikLink.noteURL(path), at: t - 200_000, extra: ["path": path]))
    }
    let inbox: [(String, String, String)] = [
      ("n_standup", "Coffee with Jan in 10 minutes", "58 Mill Lane, Manchester. He wants to talk about item 1."),
      ("n_mail", "3 emails need an answer", "Jan asks about item 1; Person A wants a call next week; the letting agent needs a signed form."),
      ("n_birthday", "Marcus's birthday is tomorrow", "Last year you sent him a book."),
    ]
    for (id, title, body) in inbox {
      docs.append(Doc(type: "inbox", kind: "inbox", ref: "inbox:\(id)", title: title, subtitle: nil, body: body, link: "suslik://inbox/\(id)", at: t - 3_600))
    }
    // Each found by its name in either of the apps' languages (as they show it), no other words.
    let actions: [(String, String, String, String)] = [
      ("new-chat", "New Chat", "suslik://chat/new", "Новый чат"), ("new-folder", "New Folder", "suslik://folder/new", "Новая папка"),
      ("inbox", "Inbox", "suslik://inbox", "Входящие"), ("meetings", "Meetings", "suslik://meetings", "Встречи"),
      ("people", "People", "suslik://people", "Люди"), ("notes", "Notes", "suslik://notes", "Заметки"),
      ("files", "Files", "suslik://files", "Файлы"), ("settings", "Settings", "suslik://settings", "Настройки"),
      ("settings-notifications", "Settings › Notifications", "suslik://settings/notifications", "Настройки уведомлений"),
      ("settings-appearance", "Settings › Appearance", "suslik://settings/appearance", "Оформление"),
      ("settings-devices", "Settings › Devices", "suslik://settings/devices", "Устройства"),
      ("settings-updates", "Settings › Updates", "suslik://settings/updates", "Обновления"),
    ]
    for (id, title, link, keys) in actions {
      docs.append(Doc(type: "action", kind: "action", ref: "action:\(id)", title: title, subtitle: nil, body: "", link: link, at: nil, keys: keys))
    }
    return docs
  }
}

extension DemoBackend {
  /// `GET /api/v1/find` and `POST /api/v1/find/opened` of the demo.
  func findData(_ method: String, _ p: [String], query: [URLQueryItem], body: Data?) throws -> Data {
    try JSONSerialization.data(withJSONObject: try findRoute(method, p, query: query, body: J(body.flatMap { try? JSONSerialization.jsonObject(with: $0) })))
  }

  private func findRoute(_ method: String, _ p: [String], query: [URLQueryItem], body: J) throws -> [String: Any] {
    func q(_ k: String) -> String? { query.first { $0.name == k }?.value }
    if method == "POST", p.count == 2, p[1] == "opened" {
      guard let ref = body["ref"].str else { throw GatewayError(status: 400, message: "ref required") }
      findOpened[ref, default: 0] += 1
      return ["recorded": true]
    }
    guard method == "GET", p.count == 1 else { throw GatewayError(status: 404, message: "not found") }
    var f = DemoFind(docs: DemoFind.corpus(chats: chatList, messages: msgs, folders: folderList, now: Date()), keyboard: keyboard)
    f.frecency = findOpened
    let types = (q("types") ?? "").split(separator: ",").map(String.init)
    return f.answer(q("q") ?? "", types: types, limit: q("limit").flatMap(Int.init), cursor: q("cursor"))
  }
}

extension DemoFind {
  /// The demo's `GET /api/v1/mentions`: the search's people, meetings, chats, files, notes, folders and inbox items in
  /// one list, best first; just "@" suggests the people and meetings of the demo (gateway docs/MENTIONS.md).
  func mentions(_ q: String, type asked: String?, limit: Int) -> [String: Any] {
    let (prefixType, text) = MentionQuery.split(q)
    let type = prefixType ?? asked.flatMap { MentionRef.types.contains($0) ? $0 : nil }
    let types = type.map { [$0] } ?? MentionRef.types
    var items: [[String: Any]] = []
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty {
      // Just "@": people first, then the newest meetings, then chats.
      for kind in ["person", "meeting", "chat", "note", "file", "folder", "inbox"] where types.contains(kind) {
        for d in docs.filter({ $0.type == kind }).sorted(by: { ($0.at ?? 0) > ($1.at ?? 0) }).prefix(kind == "person" ? 4 : 2) {
          var item: [String: Any] = ["type": d.type, "kind": d.kind, "ref": d.ref, "title": d.title, "why": [String](), "deepLink": d.link,
                                     "titleHighlights": [Any](), "snippet": "", "highlights": [Any]()]
          item["subtitle"] = d.subtitle
          item["at"] = d.at
          for (k, v) in d.extra { item[k] = v }
          if items.count < 2 { item["context"] = "recent" }
          items.append(item)
        }
      }
    } else {
      let groups = answer(trimmed, types: types, limit: limit, cursor: nil)["groups"] as? [[String: Any]] ?? []
      items = groups.flatMap { $0["items"] as? [[String: Any]] ?? [] }
        .sorted { ($0["score"] as? Double ?? 0) > ($1["score"] as? Double ?? 0) }
    }
    let out = items.prefix(limit).map { i -> [String: Any] in
      var i = i
      if let ref = i["ref"] as? String, ref.hasPrefix("file:") {
        // The demo's file refs carry where the file was sent; a mention names the file.
        i["ref"] = "file:" + (ref.split(separator: ":").dropFirst().first.map(String.init) ?? "")
      }
      i["label"] = MentionText.cleanLabel(i["title"] as? String ?? "")
      if let m = i["moment"] as? [String: Any], let t = m["t"] as? Double { i["t"] = t }
      return i
    }
    return ["query": ["text": text, "type": type as Any? ?? NSNull()], "types": MentionRef.types, "items": Array(out)]
  }
}

extension DemoBackend {
  /// `GET /api/v1/mentions` of the demo.
  func mentionsData(query: [URLQueryItem]) throws -> Data {
    func q(_ k: String) -> String? { query.first { $0.name == k }?.value }
    let f = DemoFind(docs: DemoFind.corpus(chats: chatList, messages: msgs, folders: folderList, now: Date()), keyboard: keyboard)
    return try JSONSerialization.data(withJSONObject: f.mentions(q("q") ?? "", type: q("type"), limit: min(20, max(1, q("limit").flatMap(Int.init) ?? 8))))
  }
}
