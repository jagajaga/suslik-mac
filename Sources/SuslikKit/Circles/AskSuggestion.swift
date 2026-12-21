import CirclesCore
import Foundation

// What Suslik wrote for a question (suslik#245, PROTOCOL.md §9 Draft and §10 `suggestion`), the "Goes automatically"
// time desk-core gives a card (suslik#270, the item's `auto`), and a card he declined (suslik#250, the item's
// `declined`): read and checked here, so the Questions tab (design 07, 07b) shows only what this device verified.
extension AskCard {
  /// The drafter's reply as the card carries it. [state]: drafting, ready or failed; [why]: a failure's code (paused,
  /// no_ai, changed, model, unsafe_text; "" otherwise). A ready one has its [kind] (answer, holding, decline), [text] in
  /// [lang], [preview] in the owner's language or nil, [used] the row ids it tells and [missing] the data parts
  /// (calendar, travel, own_parts) it needed and this circle does not share.
  public struct Suggestion: Equatable, Sendable {
    /// The longest reply desk-core takes from the drafter, in code points (as it checks it again).
    public static let longest = 1200
    static let whys: Set<String> = ["paused", "no_ai", "changed", "model", "unsafe_text"]
    static let kinds: Set<String> = ["answer", "holding", "decline"]
    public static let dataParts = ["calendar", "travel", "own_parts"]

    public let state: String
    public let why: String
    public let kind: String?
    public let text: String?
    public let preview: String?
    public let lang: String?
    public let used: [String]
    public let missing: [String]

    public var isReady: Bool { state == "ready" && text != nil }

    static func failed(_ why: String) -> Suggestion {
      Suggestion(state: "failed", why: why, kind: nil, text: nil, preview: nil, lang: nil, used: [], missing: [])
    }

    /// [v] read against desk-llm-proxy's key ([components]), the card's [askSHA256] and [asker]: nil when it is not there
    /// or reads as no state at all; a ready draft that does not verify is "failed" with why "model" (the card never
    /// shows a text the drafter did not sign for this ask), and one whose text is not canonical, too long, or holds what
    /// a body may not (a link, a hidden character) is failed with "unsafe_text".
    static func read(_ v: Value?, components: [String: String], askSHA256: String, asker: String) -> Suggestion? {
      guard let s = v, !s.isNull, let state = s["state"]?.string, ["drafting", "ready", "failed"].contains(state) else { return nil }
      if state == "drafting" { return Suggestion(state: state, why: "", kind: nil, text: nil, preview: nil, lang: nil, used: [], missing: []) }
      if state == "failed" { return failed(s["why"]?.string.flatMap { whys.contains($0) ? $0 : nil } ?? "model") }
      guard let signed = s["signed"], signed["by"]?.string == "desk-llm-proxy",
        let d = ComponentSig.verify(signed: signed, kind: "draft", components: components),
        d["k"]?.string == "draft", d["ask_sha256"]?.string == askSHA256, d["asker"]?.string == asker
      else { return failed("model") }
      guard let kind = d["kind"]?.string else { return failed(d["why"]?.string == "unsafe_text" ? "unsafe_text" : "model") }
      let preview = d["preview"].flatMap { $0.isNull ? Value?.none : $0 }
      guard kinds.contains(kind), let lang = d["lang"]?.string, let text = d["text"]?.string, sound(text),
        preview == nil || preview?.string.map(sound) == true
      else { return failed("unsafe_text") }
      return Suggestion(state: state, why: "", kind: kind, text: text, preview: preview?.string, lang: lang,
                        used: d["used"]?.array?.compactMap(\.string) ?? [],
                        missing: d["missing"]?.array?.compactMap(\.string).filter { dataParts.contains($0) } ?? [])
    }

    /// A text as a body may be signed: not empty, at most `longest` code points, already in its canonical form, no
    /// link (desk-core's check refuses one), and nothing in it that BodyCheck refuses.
    static func sound(_ t: String) -> Bool {
      !t.isEmpty && t.unicodeScalars.count <= longest && Array(BodyForm.of(t).unicodeScalars) == Array(t.unicodeScalars) && !t.contains("://")
        && BodyCheck.refusal(t) == nil
    }
  }

  /// Whether the card shows what Suslik wrote as its answer: a verified card with a ready reply. The card then has one
  /// text, Suslik's: what goes is that, never the template under it (the owner's decision of 2026-12-19).
  public var showsSuggestion: Bool { verified && suggestion?.isReady == true }

  /// What the card's Send signs.
  public enum CardSend: Equatable, Sendable {
    /// The template the card shows, in one tap.
    case drafted
    /// What Suslik wrote, exactly, as his own words: draft-check reads it before it is signed.
    case suggestion(String)
  }

  /// What Send signs, or nil when the card has no Send: the answer the card shows is the answer signed, never another. A
  /// card showing what Suslik wrote sends exactly its text (nothing while its person is on hold, its asker suspended, or
  /// its days not checked); any other sends the template it shows, when it answers every part.
  public var cardSend: CardSend? {
    // a phone the log has not confirmed gets nothing (awaitsConfirm): its card has "Confirm it's {person}" instead
    guard verified, state == "open", draftMayGo, !["suspended", "hold"].contains(readyCode), !awaitsConfirm else { return nil }
    if showsSuggestion, let t = suggestion?.text { return .suggestion(t) }
    return hasAllDrafts ? .drafted : nil
  }

  /// What Edit's field starts with: the answer the card shows (what Suslik wrote, else the template's text).
  public var editStart: String { showsSuggestion ? suggestion?.text ?? "" : body ?? "" }

  /// The language of the answer Edit starts from: what Suslik wrote is in its own, anything else in the asker's.
  public var editLang: String { showsSuggestion ? suggestion?.lang ?? lang : lang }

  /// The intents of a template answer that a circle may answer automatically (auto_switch.set), and those that quote him.
  static let dayIntents: Set<String> = ["availability", "plans", "meeting_request", "whereabouts"]
  static let quoteIntents: Set<String> = ["recommendation", "preference", "status"]

  /// Ready codes that hold a whole card, not a part (PROTOCOL.md §8.4).
  public static let heldWhole: Set<String> = ["suspended", "no_approval"]

  /// Whether this card may still go out automatically unless he answers first: open with a body, not on hold or waiting
  /// for its first standard answer, and every part an intent whose automatic answers its circle switched on. "May" is
  /// this app's own, wider reckoning (only desk-core knows whether and when: `autoReleaseAt`), so a card that can not go
  /// is never said to be safe.
  public func mayGoAutomatically(_ ledger: CirclesLedger) -> Bool {
    guard verified, state == "open", body != nil, !Self.heldWhole.contains(readyCode), readyCode != "hold", !parts.isEmpty,
      let c = circle ?? ledger.circle(of: person)
    else { return false }
    return parts.allSatisfy { Self.dayIntents.contains($0.intent) && ledger.autoOn(c, $0.intent) }
  }

  /// When what Suslik wrote goes by itself unless he answers first (ms), as desk-core says it (the item's `auto`:
  /// `goes` true with its `release_at`); nil when nothing goes without him, or desk-core does not say.
  public var autoReleaseAt: Int64? {
    // nothing goes by itself to a phone the log has not confirmed (desk-sender's rule too): never said it would
    guard verified, state == "open", !awaitsConfirm, let a = item["auto"], a["goes"]?.bool == true, let at = a["release_at"]?.int, at > 0 else { return nil }
    return at
  }

  /// The list's "declined just now" (suslik#250: {until, person, title, line, tell_no}): he declined it, quietly, and
  /// until `until` the one thing it takes is "Tell {person} no". nil when it has none, or its time is over.
  public func declined(now: Int64) -> Value? {
    guard let d = item["declined"], let until = d["until"]?.int, until > now else { return nil }
    return d
  }

  /// Declined, whether or not "Tell {person} no" is still open: it waits for nothing more from him.
  public var wasDeclined: Bool { item["declined"]?.object != nil }

  /// Where a ready reply's facts come from, by the card's parts whose rows it tells (its `used`): one entry per data
  /// part in the parts' order, each (calendar, free_busy, travel or own_parts) with the days its parts cover (nil for
  /// his own words, or a part without days). A card that lists no rows on its parts names its drafted ones. Empty when it
  /// tells none ("Suslik wrote this").
  public var suggestionFrom: [(part: String, from: String?, to: String?)] {
    guard showsSuggestion, let s = suggestion, !s.used.isEmpty else { return [] }
    let partsOnCard = obj["parts"]?.array ?? []
    let listed = partsOnCard.contains { $0["rows"]?.array?.isEmpty == false }
    var out: [(part: String, from: String?, to: String?)] = []
    for (i, p) in parts.enumerated() {
      let rows = i < partsOnCard.count ? partsOnCard[i]["rows"]?.array?.compactMap(\.string) ?? [] : []
      let tells = listed ? rows.contains { s.used.contains($0) } : p.draft
      // a calendar part at a free/busy precision tells only free or busy: said so ("your calendar, as free/busy")
      let part: String? = p.intent == "whereabouts" ? "travel"
        : Self.dayIntents.contains(p.intent) ? (p.precision.hasPrefix("free_busy") ? "free_busy" : "calendar")
        : Self.quoteIntents.contains(p.intent) ? "own_parts" : nil
      guard tells, let part else { continue }
      let from = part == "own_parts" ? nil : p.from, to = from == nil ? nil : p.to
      if let i = out.firstIndex(where: { $0.part == part }) {
        if let from, let to {
          out[i].from = out[i].from.map { min($0, from) } ?? from
          out[i].to = out[i].to.map { max($0, to) } ?? to
        }
      } else {
        out.append((part, from, to))
      }
    }
    return out
  }
}

extension CirclesModel {
  /// A person's first name, as a card speaks of them ("Dana asks", "Tell Dana no"): the name's first word.
  public nonisolated static func firstName(_ name: String) -> String {
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return n.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
  }

  /// How long ago [then] was ("just now", "12 min ago", "3 hr ago", "2 days ago"): a card's head line (design 07), the
  /// span as the platform says it in the words' language, in whole minutes, hours or days. Under a minute, or a time
  /// ahead (a clock off by a little), is "just now".
  public func ago(_ then: Int64) -> String {
    let s = max(0, now() - then) / 1000
    if s < 60 { return word("ago.now") }
    let f = DateComponentsFormatter()
    var cal = Calendar(identifier: .gregorian)
    cal.locale = wordsLocale
    f.calendar = cal
    f.unitsStyle = .short
    f.allowedUnits = s < 3600 ? [.minute] : s < 86_400 ? [.hour] : [.day]
    f.maximumUnitCount = 1
    let whole: Int64 = s < 3600 ? s / 60 * 60 : s < 86_400 ? s / 3600 * 3600 : s / 86_400 * 86_400
    let span = f.string(from: TimeInterval(whole)) ?? ""
    return word("ago.span").replacingOccurrences(of: "{span}", with: span)
  }

  /// Where what Suslik wrote comes from, in desk-core's words (design 07): "Suslik wrote this from your calendar", two
  /// sources joined by suggestion.from.and, or "Suslik wrote this" when it tells none.
  public func suggestionFrom(_ c: AskCard) -> String {
    let from = c.suggestionFrom.map { word("suggestion.from.\($0.part)") }.filter { !$0.isEmpty }
    guard let last = from.last else { return word("suggestion.from.nothing") }
    let joined = from.dropLast().reversed().reduce(last) { b, a in
      word("suggestion.from.and").replacingOccurrences(of: "{a}", with: a).replacingOccurrences(of: "{b}", with: b)
    }
    return word("suggestion.from").replacingOccurrences(of: "{from}", with: joined)
  }

  /// What a reply did not have: the data parts this circle does not share, a line each.
  public func suggestionMissing(_ s: AskCard.Suggestion) -> [String] { s.missing.map { word("suggestion.missing.\($0)") }.filter { !$0.isEmpty } }

  /// Why there is no reply to show (still being written, or the reason it failed); nil for a ready one or none.
  public func suggestionState(_ s: AskCard.Suggestion?) -> String? {
    switch s?.state {
    case "drafting": return word("suggestion.drafting")
    case "failed":
      let w = word("suggestion.failed.\(s?.why ?? "model")")
      return w.isEmpty ? word("suggestion.failed.model") : w
    default: return nil
    }
  }

  /// "Goes automatically at 19:45 unless you answer first": the card's release time at this device's clock, with its
  /// day when it is not today ("tomorrow at 09:45", "on Wed 23 Dec at 09:45"): a release after the evening digest is the
  /// next morning's.
  public func autoLine(_ c: AskCard) -> String? {
    guard let at = c.autoReleaseAt, !answered(c) else { return nil }
    let d = Date(timeIntervalSince1970: Double(at) / 1000), today = Date(timeIntervalSince1970: Double(now()) / 1000)
    let cal = Calendar.autoupdatingCurrent
    let t = When.time(d, calendar: cal, locale: wordsLocale)
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: today), to: cal.startOfDay(for: d)).day ?? 0
    let w = days == 0 ? word("auto.goes") : days == 1 ? word("auto.goes.tomorrow")
      : word("auto.goes.day").replacingOccurrences(of: "{day}", with: When.weekdayDay(d, calendar: cal, locale: wordsLocale))
    return w.replacingOccurrences(of: "{time}", with: t)
  }

  /// The tab's one line on what it is (design 07: "… Nothing goes out until you tap Send"), only while it is true of
  /// every card on it and of the page around it: each shows what Suslik wrote and none failed its check; desk-core says
  /// of none that it goes by itself; no circle answers anything by itself (so no card may go without a tap, and no
  /// question coming in would: wider than mayGoAutomatically, which it covers); and nothing went automatically today
  /// (today's automatic answers are on this page, under it).
  public var showsIntro: Bool {
    let open = openCards
    // "an answer to each question" is not true while a phone to confirm holds a question back (as Android has it)
    return !open.isEmpty && open.allSatisfy { $0.showsSuggestion && $0.autoReleaseAt == nil }
      && !ledger.autoOnAnywhere && (autoSummary?.sentCount ?? 0) == 0 && !phonesToConfirm.contains { $0.held > 0 }
  }

  /// The "Filled in from your 3 most recent answers" line: about the template, so only under the template. A card that
  /// shows what Suslik wrote sends that, and says where it came from in its own label.
  public func learnedLine(_ c: AskCard) -> String? {
    if !answered(c), c.showsSuggestion { return nil }
    return ServerLine.filled(face(c).learned, ["person": personName(c.person)])
  }

  /// The digest's questions the Questions tab asks (the calendar changes he has not seen, "Seen all"; a quote whose
  /// permission lapsed): an automatic answer falls back while there are unseen changes, so they are cleared here. A
  /// calendar's sorting is asked in Settings ▸ Circles.
  public var changeQuestions: [DigestQuestion] { digestQuestions.filter { $0.kind != "calendar" } }
}
