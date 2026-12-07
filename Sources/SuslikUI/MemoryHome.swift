import Foundation
import SuslikKit

// feature: memory.page
/// The Memory page in plain words (owner: "this page is so overloaded and impossible to understand"): what its top
/// says, what needs him, Details' numbers and the review screens' words. Three questions first: is memory working
/// (`status`), what does it know (`knows`), does anything need me (`needs`); then one list of sources and one Details
/// row. The data problems themselves are never listed on the page: only their count, which opens a review screen of
/// that one kind (`reviewKinds`). The same words as Android (core MemoryHome).
public enum MemoryHome {
  /// The kinds of data problem with a review screen: each needs his answer, and the apps can carry it out.
  public static let reviewKinds = ["duplicate", "junk_person", "bad_date"]

  // MARK: is memory working?

  public enum Tone: Sendable { case ok, working, paused, problem, off }
  public enum Opens: Sendable { case details, cap }

  public struct Status: Equatable, Sendable {
    public var tone: Tone
    public var title: String
    public var detail: String?
    /// 0…1 while it reads history in.
    public var bar: Double?
    public var opens: Opens = .details
  }

  /// One line that is true now: reading in (how far, how long), paused until when and why, not reading anything new
  /// since a day, up to date (or up to date except a source that is behind).
  public static func status(_ m: MemoryImport?, setup: MemorySourceList?, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                            locale: Locale = .autoupdatingCurrent) -> Status {
    let behind = (setup?.sources ?? []).filter { $0.kind != .other && $0.state.needsLook }.map(HealthWords.name)
    func except() -> Status {
      Status(tone: .paused, title: String(localized: "Up to date, except \(names(behind))"), detail: String(localized: "See what needs you below"))
    }
    guard let m else {
      return behind.isEmpty ? Status(tone: .off, title: String(localized: "Checking memory…")) : except()
    }
    let waiting = m.left > 0 ? String(localized: "\(m.left.formatted()) more to read in; nothing is lost.") : nil
    func moment(_ d: Date) -> String { Self.moment(d, now: now, calendar: calendar, locale: locale) }
    // after a verb: "at 19:00" today, "Wed 9 Dec, 19:00" another day (a next run, a next try)
    func atMoment(_ d: Date) -> String {
      calendar.isDate(d, inSameDayAs: now) ? String(localized: "at \(moment(d))") : moment(d)
    }
    switch m.state {
    case .off:
      return Status(tone: .off, title: String(localized: "Nothing goes into memory yet"), detail: String(localized: "Turn on a source below"))
    case .paused:
      let until = m.pausedUntil.flatMap { $0 > now ? String(localized: "Paused until \(moment($0))") : nil } ?? String(localized: "Paused")
      let why: String? = switch m.pausedReason {
      case .cap: String(localized: "The AI limit you set is reached.")
      case .monthlyLimit: String(localized: "Your monthly AI limit is reached.")
      case .subscription: String(localized: "Your AI plan's weekly limit is used up.")
      case nil: nil
      }
      return Status(tone: .paused, title: until, detail: join(why, waiting), opens: m.pausedReason == .cap ? .cap : .details)
    case .stalled:
      let since = m.stalledSince.map { String(localized: "Not reading anything new since \(When.monthDay($0, now: now, calendar: calendar, locale: locale))") }
        ?? String(localized: "Not reading anything new for over a day")
      let next = m.nextRun.flatMap { $0 > now ? String(localized: "Next try \(atMoment($0))") : nil } ?? String(localized: "Suslik keeps trying")
      return Status(tone: .problem, title: since, detail: join(next, waiting))
    case .waiting:
      return Status(tone: .working, title: String(localized: "Counting what to read in…"))
    case .importing where m.total == 0:
      return Status(tone: .working, title: String(localized: "Counting what to read in…"))
    case .importing where m.left > 0:
      let more = String(localized: "\(m.left.formatted()) more to read in")
      if m.moving(at: now) || m.continuous {
        let pct = (m.fraction ?? 0).formatted(.percent.precision(.fractionLength(0)).locale(locale))
        let left = m.secondsLeft.flatMap { $0 > 0 ? MemoryImportText(status: m, now: now, locale: locale).timeLeft($0) : nil }
        return Status(tone: .working, title: String(localized: "Reading in your history · \(pct)"),
                      detail: left.map { capital($0) + " · " + more } ?? more, bar: m.fraction)
      }
      let next = m.nextRun.flatMap { $0 > now ? String(localized: "Next run \(atMoment($0))") : nil } ?? String(localized: "Waiting for the next run")
      return Status(tone: .working, title: next, detail: more)
    case .importing, .done:
      if !behind.isEmpty { return except() }
      return Status(tone: .ok, title: String(localized: "Up to date"),
                    detail: m.lastAdded.map { String(localized: "Last added \(When.ago($0, now: now))") })
    }
  }

  /// "19:00" today, "Wed 9 Dec, 19:00" within the week, "9 Dec, 19:00" later: a pause's end.
  public static func moment(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    let time = When.time(d, calendar: calendar, locale: locale)
    if calendar.isDate(d, inSameDayAs: now) { return time }
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
    var day = When.monthDay(d, now: now, calendar: calendar, locale: locale)
    if days > 0 && days < 7 {
      let f = DateFormatter()
      f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone
      f.setLocalizedDateFormatFromTemplate("EEE")
      day = f.string(from: d) + " " + day
    }
    return "\(day), \(time)"
  }

  // MARK: what does it know?

  public struct Knows: Equatable, Sendable {
    public var title: String
    public var from: String?
  }

  /// "612 people · 64,905 facts" and "From Telegram, WhatsApp and Gmail"; nil when the server says neither number.
  public static func knows(_ h: GraphHealth?, setup: MemorySourceList?) -> Knows? {
    var parts: [String] = []
    if let n = h?.registry?["active"] { parts.append(count(n, "person", "people")) }
    if let n = h?.totals["facts"] { parts.append(count(n, "fact", "facts")) }
    guard !parts.isEmpty else { return nil }
    let from = (setup?.sources ?? []).filter { $0.kind != .other && $0.state.count > 0 }.map(HealthWords.name)
    return Knows(title: parts.joined(separator: " · "), from: from.isEmpty ? nil : String(localized: "From \(names(from))"))
  }

  /// "Telegram", "Telegram and Gmail", "A, B, C and D", "A, B, C and 3 more".
  public static func names(_ list: [String]) -> String {
    switch list.count {
    case 0: ""
    case 1: list[0]
    case ...4: list.dropLast().joined(separator: ", ") + String(localized: " and ") + list[list.count - 1]
    default: list.prefix(3).joined(separator: ", ") + String(localized: " and \((list.count - 3).formatted()) more")
    }
  }

  // MARK: ask

  public static var askTitle: String { String(localized: "Ask what Suslik knows…") }
  public static var askHint: String { String(localized: "About a person, a place or anything else") }
  /// The question the new chat starts with (he reads it and sends it himself).
  public static func askPrompt(_ about: String) -> String {
    String(localized: "What do you know about \(about.trimmingCharacters(in: .whitespacesAndNewlines))? Say where each thing comes from.")
  }

  // MARK: does anything need me?

  public struct Need: Equatable, Sendable, Identifiable {
    /// "source" (its id in `source`) or a review kind.
    public var kind: String
    public var source: String?
    public var count: Int
    public var title: String
    public var detail: String?
    public var id: String { kind + ":" + (source ?? "") }
    public var isReview: Bool { MemoryHome.reviewKinds.contains(kind) }
  }

  public static var needsHeader: String { String(localized: "Needs You") }
  public static var nothingNeedsYou: String { String(localized: "Nothing needs you") }

  /// Only what he can act on, broken sources first (the badge's reasons without the import's own pause or stall: the
  /// status says those, and they are not his to fix), then each review kind with problems the apps can answer.
  public static func needs(_ o: MemoryOverview, setup: MemorySourceList?, issues: GraphIssues?) -> [Need] {
    var out: [Need] = []
    func name(_ id: String) -> String {
      o.sources.first { $0.id == id }?.connector?.title ?? setup?[id].map(HealthWords.name) ?? HealthWords.name(id)
    }
    for a in o.attention {
      switch a {
      case .missingKey(let s, _) where !out.contains { $0.source == s }:
        out.append(Need(kind: "source", source: s, count: 1, title: String(localized: "\(name(s)) needs a key"), detail: String(localized: "Click to add it")))
      case .signIn(let s) where !out.contains { $0.source == s }:
        out.append(Need(kind: "source", source: s, count: 1, title: String(localized: "Sign in to \(name(s)) again"), detail: String(localized: "Its service signed Suslik out")))
      case .stale(let s) where !out.contains { $0.source == s }:
        let st = setup?[s]?.state
        // behind because the import waits (paused, stalled): the status line says it, nothing for him to do here
        let waits = o.memoryImport?.state == .paused || o.memoryImport?.state == .stalled
        if waits && st?.feed != .failed { continue }
        if st?.feed == .failed {
          out.append(Need(kind: "source", source: s, count: 1, title: String(localized: "\(name(s)) couldn't be read last time"),
                          detail: String(localized: "Click to see why and try again")))
        } else {
          let late = st.map { HealthWords.badge($0, reading: nil, unconnected: nil).text } ?? String(localized: "behind")
          out.append(Need(kind: "source", source: s, count: 1, title: String(localized: "\(name(s)) is \(late.lowercased())"), detail: String(localized: "Its newest messages aren't in memory yet")))
        }
      default: break
      }
    }
    for kind in reviewKinds {
      let items = issues?.items.filter { $0.kind == kind } ?? []
      guard items.contains(where: { !primary($0).isEmpty }) else { continue }
      let n = max(items.count, issues?.counts[kind] ?? 0)
      out.append(Need(kind: kind, source: nil, count: n, title: needTitle(kind, n), detail: needDetail(kind)))
    }
    return out
  }

  public static func needTitle(_ kind: String, _ n: Int) -> String {
    switch kind {
    case "duplicate": n == 1 ? String(localized: "1 “same person?” question") : String(localized: "\(n.formatted()) “same person?” questions")
    case "junk_person": String(localized: "\(count(n, "contact", "contacts")) that may not be people")
    case "bad_date": String(localized: "\(count(n, "fact", "facts")) with dates that look wrong")
    default: String(localized: "\(n.formatted()) to check")
    }
  }

  public static func needDetail(_ kind: String) -> String? {
    switch kind {
    case "duplicate": String(localized: "Suslik isn't sure whether two contacts are one person")
    case "junk_person": String(localized: "Bots, channels or services listed as people")
    case "bad_date": String(localized: "Fix the date, remove the fact or keep it as is")
    default: nil
    }
  }

  // MARK: sources and Details' row

  public static var sourcesHeader: String { String(localized: "Sources") }
  public static var detailsTitle: String { String(localized: "Details") }
  public static var detailsHint: String { String(localized: "Numbers, AI limit and how memory is filled") }

  // MARK: Details

  public struct Count: Equatable, Sendable, Identifiable {
    public var key: String
    public var title: String
    public var about: String
    public var id: String { key }
  }

  public struct Group: Equatable, Sendable, Identifiable {
    public var title: String
    public var counts: [Count]
    public var id: String { title }
  }

  public static var howTitle: String { String(localized: "How Memory Is Filled") }
  public static var aiTitle: String { String(localized: "AI Limit") }

  /// The numbers worth knowing, each explained in one line; the ones nobody can act on are not shown anywhere.
  public static func details(_ h: GraphHealth?) -> [Group] {
    guard let h else { return [] }
    func c(_ v: [String: Int]?, _ key: String, _ one: String, _ other: String, _ about: String) -> Count? {
      v?[key].map { Count(key: key, title: count($0, one, other), about: about) }
    }
    let groups: [(String, [Count?])] = [
      (String(localized: "What's in Memory"), [
        c(h.totals, "episodes", "conversation, mail or note read", "conversations, mails and notes read",
          String(localized: "Each chat day, mail thread or note counts once")),
        c(h.totals, "entities", "name it knows", "names it knows",
          String(localized: "People, places, companies and things it has seen named")),
        c(h.totals, "facts", "fact", "facts",
          String(localized: "Single things it learned, like where someone works")),
      ]),
      (String(localized: "People"), [
        c(h.registry, "active", "person", "people",
          String(localized: "One entry per real person, across all your apps")),
        c(h.registry, "merged", "duplicate joined", "duplicates joined",
          String(localized: "Contacts found to be the same person and made one")),
      ]),
      (String(localized: "Who Knows Whom"), [
        c(h.network, "people", "person in your circles", "people in your circles",
          String(localized: "People who show up with you in chats and meetings")),
        c(h.network, "circles", "circle", "circles",
          String(localized: "Groups of people who know each other, like family or a team")),
      ]),
    ]
    return groups.compactMap { t, cs in
      let list = cs.compactMap { $0 }
      return list.isEmpty ? nil : Group(title: t, counts: list)
    }
  }

  // MARK: review screens

  public static func reviewTitle(_ kind: String) -> String {
    switch kind {
    case "duplicate": String(localized: "Same Person?")
    case "junk_person": String(localized: "Not People?")
    case "bad_date": String(localized: "Dates That Look Wrong")
    default: String(localized: "Check")
    }
  }

  public static func reviewIntro(_ kind: String) -> String? {
    switch kind {
    case "duplicate": String(localized: "Suslik isn't sure whether these are one person. Tell it, and it stops asking.")
    case "junk_person": String(localized: "These look like bots, channels or services, not people. Mark them, and they leave your people.")
    case "bad_date": String(localized: "These facts have dates that can't be right. Fix the date, remove the fact, or keep it as it is.")
    default: nil
    }
  }

  public static var reviewDone: String { String(localized: "Nothing left to check here") }

  /// The answers shown as buttons on a review card, in order; the rest (open, ask) are in its menu.
  public static func primary(_ i: GraphIssue) -> [GraphIssue.Action] {
    let kinds: [String] = switch i.kind {
    case "bad_date": ["fix_date", "remove", "fine"]
    case "duplicate": ["merge", "different"]
    case "junk_person": ["not_person", "rename"]
    default: []
    }
    return kinds.compactMap { k in i.actions.first { $0.kind == k && $0.available } }
  }

  /// What the buttons do not show (open, ask), behind the card's menu.
  public static func more(_ i: GraphIssue) -> [GraphIssue.Action] {
    let shown = Set(primary(i).map(\.id))
    return i.actions.filter { $0.available && !shown.contains($0.id) }
  }

  /// The card's title: the fact as stored, in quotes; the server's title (in the app's words) for the others.
  public static func cardTitle(_ i: GraphIssue) -> String {
    if case .fact(_, let fact, _, _, _) = i.subject, !fact.isEmpty { return "«\(fact)»" }
    return GraphText.title(i)
  }

  /// Why, in plain words, and where it comes from: "This date looks wrong: it ends (1 Mar) before it starts (1 Dec)."
  public static func cardDetail(_ i: GraphIssue, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    guard case .fact(_, _, let valid, let invalid, let place) = i.subject else { return i.detail }
    func day(_ s: String) -> String { When.isoDay(s, now: now, calendar: calendar, locale: locale) }
    let why: String
    if let v = valid, let e = invalid, e < v {
      why = String(localized: "This date looks wrong: it ends (\(day(e))) before it starts (\(day(v))).")
    } else if let v = valid {
      why = String(localized: "This date looks wrong: it is dated \(day(v)), more than a year from now.")
    } else {
      why = String(localized: "This date looks wrong.")
    }
    let fromDetail = i.detail.range(of: "; in ").map { String(i.detail[$0.upperBound...]) }
    let where_ = place?.name.flatMap { $0.isEmpty ? nil : $0 } ?? fromDetail
    return where_.map { why + "\n" + String(localized: "From \($0)") } ?? why
  }

  public static var fixDateTitle: String { String(localized: "When did this happen?") }
  public static func fixDateHint(_ i: GraphIssue) -> String {
    if case .fact(_, _, _, let invalid, _) = i.subject, invalid != nil {
      return String(localized: "This sets the day it happened; the end date before it is cleared.")
    }
    return String(localized: "This sets the day it happened.")
  }
  public static var removeConfirm: String { String(localized: "Remove this fact from memory? Suslik will stop using it.") }

  /// "2,423 people", "1 fact": the number grouped as the reader's locale groups it, the noun in English as the rest.
  public static func count(_ n: Int, _ one: String, _ other: String) -> String { "\(n.formatted()) \(n == 1 ? one : other)" }

  private static func capital(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

  private static func join(_ a: String?, _ b: String?) -> String? {
    switch (a, b) {
    case (nil, nil): nil
    case (let a?, nil): a
    case (nil, let b?): b
    case (let a?, let b?): a + " " + b
    }
  }
}
