import Foundation
import SuslikKit

// feature: graphs
/// The Graphs section's words in the system's language. The server's titles and details are English, so whatever
/// can be said from the structured fields (counts, places, dates, kinds) is said here; the rest is shown as it came.
public enum GraphText {
  /// A dot's label: "You", a meeting's day ("Nov 17"), else the server's short label.
  public static func label(_ n: GraphNode) -> String {
    switch n.kind {
    case .you: return String(localized: "You")
    case .meeting:
      // The day and what it was about: five meetings on one day are five different things.
      let when = n.meta.date.map(day) ?? n.label
      guard n.name != n.label, !n.name.isEmpty else { return when }
      return when + " · " + (n.name.count > 26 ? String(n.name.prefix(25)).trimmingCharacters(in: .whitespaces) + "…" : n.name)
    case .place:
      // Their own chat or thread says what it is, not their name again (beside them on the path).
      guard let p = n.place else { return n.label }
      switch p.kind {
      case "chat" where p.person != nil: return String(localized: "Chat")
      case "email" where p.person != nil: return String(localized: "Email")
      case "meetings": return String(localized: "Meetings")
      case "assistant": return "Суслик"
      default: return n.label
      }
    default: return n.label
    }
  }

  /// A tie's other end in a list: "You" for him (never his own name: he is not his own tie), a meeting's day and
  /// title, else the full name.
  public static func tieName(_ n: GraphNode) -> String {
    switch n.kind {
    case .you: return String(localized: "You")
    case .meeting: return label(n) == n.name ? n.name : label(n)
    default: return n.name
    }
  }

  /// Where the label does not fit: a meeting's day alone.
  public static func shortLabel(_ n: GraphNode) -> String? {
    n.kind == .meeting ? n.meta.date.map(day) : nil
  }

  /// "2026-11-17" as "Nov 17" (with the year when it is another one); anything else as it came.
  public static func day(_ iso: String) -> String { When.isoDay(iso) }

  /// The canvas's title: "Your Circles", "Network Around Marcus", "How You Know Jan", "Meetings of the Last 60 Days".
  public static func title(_ a: GraphAnswer) -> String {
    switch a.view {
    case "network": return String(localized: "Your Circles")
    case "person":
      let n = a.subject?.name ?? ""
      return a.note != nil ? String(localized: "How You Know \(n)") : String(localized: "Network Around \(n)")
    case "path":
      let n = a.subject?.name ?? ""
      if let s = a.source, !a.sourceIsYou { return String(localized: "How \(s.name) Knows \(n)") }
      return String(localized: "How You Know \(n)")
    case "meetings":
      let d = Int(a.metrics["days"] ?? 0)
      return d > 0 ? String(localized: "Meetings of the Last \(d) Days") : String(localized: "Meetings")
    default: return a.title
    }
  }

  /// One line under the title: what is drawn of how much.
  public static func stats(_ a: GraphAnswer) -> String {
    var parts: [String] = []
    switch a.view {
    case "network":
      let shown = a.nodes.count
      if let total = a.total, total > shown { parts.append(String(localized: "\(shown) of \(total) people")) } else { parts.append(people(shown)) }
      if let c = a.metrics["circles"] { parts.append(circles(Int(c))) }
    case "person":
      if let t = a.metrics["ties"] { parts.append(ties(Int(t))) }
      if let total = a.total, total > a.nodes.count { parts.append(String(localized: "\(a.nodes.count) shown")) }
    case "path":
      if let s = a.summary {
        if s.direct { parts.append(String(localized: "You talk directly")) }
        if s.mutualTotal > 0 { parts.append(mutual(s.mutualTotal)) }
        if let c = s.chain, c.count > 2 { parts.append(String(localized: "Through \(c.count - 2) people")) }
      }
    case "meetings":
      if let m = a.metrics["meetings"] { parts.append(meetings(Int(m))) }
      if let p = a.metrics["people"], p > 0 { parts.append(people(Int(p))) }
      if let t = a.metrics["topics"], t > 0 { parts.append(topics(Int(t))) }
      if let s = a.metrics["shownMeetings"], let m = a.metrics["meetings"], m > s { parts.append(String(localized: "the newest \(Int(s)) drawn")) }
    default: break
    }
    return parts.joined(separator: " · ")
  }

  public static func people(_ n: Int) -> String { String(localized: "\(n) people") }
  public static func circles(_ n: Int) -> String { String(localized: "\(n) circles") }
  public static func ties(_ n: Int) -> String { String(localized: "\(n) ties") }
  public static func mutual(_ n: Int) -> String { String(localized: "\(n) mutual contacts") }
  public static func meetings(_ n: Int) -> String { String(localized: "\(n) meetings") }
  public static func topics(_ n: Int) -> String { String(localized: "\(n) topics") }
  public static func facts(_ n: Int) -> String { String(localized: "\(n) facts") }
  public static func inMeetings(_ n: Int) -> String { String(localized: "in \(n) meetings") }

  /// A place on its own: "Chat «Jan Novak»", "Group «Lab»", "Email «Jan Novak»", "Recorded meetings".
  public static func place(_ p: GraphPlace) -> String {
    let name = p.name ?? p.ns
    switch p.kind {
    case "chat": return String(localized: "Chat «\(name)»")
    case "email": return String(localized: "Email «\(name)»")
    case "group": return String(localized: "Group «\(name)»")
    case "meetings": return String(localized: "Recorded meetings")
    case "assistant": return String(localized: "Your chat with Суслик")
    default: return name
    }
  }

  /// What ties two people, one line per piece of evidence, the strong first: "Direct chat", "Both in group «Lab»
  /// (12 members)", "Both at 3 meetings", "Named together in 1 meeting".
  public static func evidence(_ e: GraphEdge) -> [String] {
    guard !e.evidence.isEmpty else { return e.detail.map { [$0] } ?? e.kinds.map(kind) }
    return sorted(e.evidence).map(line)
  }

  /// Strong first, then the most of it.
  public static func sorted(_ list: [GraphEvidence]) -> [GraphEvidence] {
    list.enumerated().sorted { ($0.element.strong ? 0 : 1, -$0.element.count, $0.offset) < ($1.element.strong ? 0 : 1, -$1.element.count, $1.offset) }.map(\.element)
  }

  /// One piece of evidence in words.
  public static func line(_ ev: GraphEvidence) -> String {
    let name = ev.title ?? ev.place?.name ?? ev.place?.ns ?? ""
    switch (ev.kind, ev.place?.kind) {
    case ("dm", _): return name.isEmpty ? String(localized: "Direct chat") : String(localized: "Direct chat «\(name)»")
    case ("email", _): return name.isEmpty ? String(localized: "Email") : String(localized: "Email «\(name)»")
    case ("group", _) where !name.isEmpty:
      return ev.members.map { String(localized: "Both in group «\(name)» (\($0) members)") } ?? String(localized: "Both in group «\(name)»")
    case ("group", _): return String(localized: "In a group together")
    case ("attended", _): return ev.count == 1 && !name.isEmpty ? String(localized: "Both at «\(name)»") : String(localized: "Both at \(meetings(ev.count))")
    case ("org", _): return String(localized: "Both at \(name)")
    case ("meeting", _): return String(localized: "Named together in \(meetings(ev.count))")
    case ("fact", "group"?): return String(localized: "\(facts(ev.count)) in group «\(name)»")
    case ("fact", "chat"?): return String(localized: "\(facts(ev.count)) in chat «\(name)»")
    case ("fact", "email"?): return String(localized: "\(facts(ev.count)) in email «\(name)»")
    case ("fact", "meetings"?): return String(localized: "\(facts(ev.count)) in recorded meetings")
    case ("fact", _): return facts(ev.count)
    case ("mention", "group"?): return String(localized: "Mentioned in group «\(name)»")
    case ("mention", "email"?): return String(localized: "Mentioned in email «\(name)»")
    case ("mention", _) where !name.isEmpty: return String(localized: "Mentioned in chat «\(name)»")
    case ("mention", _): return String(localized: "Mentioned")
    default: return ev.place.map(place) ?? (name.isEmpty ? ev.kind : name)
    }
  }

  /// Its second line: when (the first and the last day), how much.
  public static func when(_ ev: GraphEvidence) -> String? {
    var parts: [String] = []
    switch ev.kind {
    case "dm", "email": if ev.count > 1 { parts.append(String(localized: "\(ev.count) days with messages")) }
    default: break
    }
    switch (ev.first, ev.date) {
    case let (f?, d?) where f != d: parts.append(day(f) + " – " + day(d))
    case let (_, d?): parts.append(day(d))
    default: break
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  // MARK: circles (feature: graphs.circles.names)

  /// The anchor place's raw title, when it says something the name does not («year2030@riverside.example» under "Riverside High,
  /// class of 2030"); nil when they are the same.
  public static func circleSubtitle(_ g: GraphGroup) -> String? {
    guard let t = g.title?.trimmingCharacters(in: .whitespaces), !t.isEmpty, t.caseInsensitiveCompare(g.label) != .orderedSame else { return nil }
    return "«\(t)»"
  }

  /// Under a circle's name: what it is, how many people, when it was last alive.
  public static func circleAbout(_ g: GraphGroup) -> String {
    var parts = [circleKind(g)]
    if let n = g.size ?? (g.members.isEmpty ? nil : g.members.count) { parts.append(people(n)) }
    if let l = g.last { parts.append(String(localized: "active \(day(l))")) }
    return parts.joined(separator: " · ")
  }

  /// Where a circle's name comes from.
  public static func nameSource(_ g: GraphGroup) -> String? {
    switch g.nameSource {
    case "owner"?:
      if let s = g.generatedName, s != g.label { return String(localized: "Your name for it; suggested: \(s)") }
      return String(localized: "Your name for it")
    case "generated"?: return String(localized: "Named from its chats and people")
    case "place"?: return String(localized: "Named after its chat")
    default: return nil
    }
  }

  /// A circle's member in its list: the other circles they are in, when he was last in touch, their ties here.
  public static func memberLine(_ n: GraphNode, circle: Int, in a: GraphAnswer) -> String {
    var parts: [String] = []
    let others = n.meta.circles.filter { $0 != circle }.compactMap { a.circle($0)?.label }
    if !others.isEmpty { parts.append(String(localized: "also in \(others.joined(separator: ", "))")) }
    if let l = n.meta.last { parts.append(String(localized: "in touch \(day(l))")) }
    let ties = a.edges(of: n.id).count
    if ties > 0 { parts.append(String(localized: "\(ties) ties here")) }
    return parts.joined(separator: " · ")
  }

  /// Why a chat was folded into a circle.
  public static func mergedReason(_ r: String) -> String {
    switch r {
    case "workplace": String(localized: "named after the workplace")
    case "same": String(localized: "the same chat")
    case "overlap": String(localized: "mostly the same people")
    case "event": String(localized: "one occasion")
    case "unnamed": String(localized: "a chat without a name")
    case "series": String(localized: "the same occasion again")
    case "same people": String(localized: "the same people")
    default: r
    }
  }

  /// Why a chat is no circle of its own.
  public static func droppedReason(_ r: String) -> String {
    switch r {
    case "event": String(localized: "one occasion, its people in no one circle")
    case "unnamed": String(localized: "no name, its people in no one circle")
    case "fewer people": String(localized: "smaller than the eight circles shown")
    default: r
    }
  }

  /// How many of his people are on screen: "30 of 136 shown — zoom in for more".
  public static func shown(_ n: Int, of total: Int) -> String {
    n >= total ? String(localized: "all \(total) shown") : String(localized: "\(n) of \(total) shown — zoom in for more")
  }

  /// A circle's title on the canvas.
  public static func circleTitle(_ g: GraphGroup) -> String { g.label.count > 34 ? String(g.label.prefix(33)) + "…" : g.label }

  /// What kind of circle it is: "Group chat", "Meeting series", "Organisation".
  public static func circleKind(_ g: GraphGroup) -> String {
    switch g.kind {
    case "group"?: String(localized: "Group chat")
    case "meetings"?: String(localized: "Meeting series")
    case "org"?: String(localized: "Organisation")
    default: String(localized: "Circle")
    }
  }

  /// What a strength is called.
  public static func strength(_ strong: Bool) -> String { strong ? String(localized: "You talk") : String(localized: "Only named together") }

  /// A tie's kind on its own (path view's edges to a place).
  public static func kind(_ k: String) -> String {
    switch k {
    case "fact": String(localized: "facts")
    case "mention": String(localized: "mentioned")
    case "group": String(localized: "a group")
    case "meeting", "meetings": String(localized: "meetings")
    case "chat": String(localized: "a chat")
    case "email": String(localized: "email")
    default: k
    }
  }

  /// A dot's second line in the details: its circle, "mutual contact", "in 3 meetings", a meeting's day.
  public static func subtitle(_ n: GraphNode, in a: GraphAnswer) -> String? {
    switch n.kind {
    case .meeting: return n.meta.date.map(day) ?? n.subtitle
    case .topic: return n.meta.meetings.map(inMeetings) ?? n.subtitle
    case .person where n.meta.meetings != nil && a.view == "meetings": return inMeetings(n.meta.meetings ?? 0)
    case .place: return n.place.map(place)
    default:
      if n.isMutual { return String(localized: "mutual contact") }
      if n.isChain { return String(localized: "between you") }
      return a.group(of: n)?.label ?? n.subtitle
    }
  }

  /// The meetings view's legend: what each colour is.
  public static func meetingsGroup(_ g: GraphGroup) -> String {
    switch g.label {
    case "meetings": String(localized: "Meetings")
    case "people": String(localized: "People")
    case "topics": String(localized: "Topics")
    default: g.label
    }
  }

  // MARK: pulse

  public static func perMonth(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(v < 10 ? 1 : 0))) }

  /// Why someone is in a list: "7 active days a month before, 1 lately".
  public static func why(_ i: PulseAnswer.Item, list: String) -> String {
    switch list {
    case "fading": return String(localized: "\(perMonth(i.beforePerMonth)) active days a month before, \(perMonth(i.recentPerMonth)) lately")
    case "rising":
      return i.beforePerMonth < 0.5
        ? String(localized: "\(perMonth(i.recentPerMonth)) active days a month lately, new this year")
        : String(localized: "\(perMonth(i.recentPerMonth)) active days a month lately, \(perMonth(i.beforePerMonth)) before")
    default: return String(localized: "\(i.lately) active days in the last two weeks")
    }
  }

  /// A source's title; an id this app does not know shows the server's label.
  /// "Telegram backup is 8 days behind": a source of the graph that is behind, named as its backup (the import into
  /// memory is another thing, with its own state on the Memory page). feature: memory.page
  // The health words both apps show (Memory's sources and data health): SuslikUI's HealthWords.
  public static func backupBehind(_ s: GraphHealth.Source) -> String { HealthWords.backupBehind(s) }
  /// "Telegram memory is 8 days behind" or "… backup is …", whichever lags (HealthWords.memoryBehind).
  public static func behind(_ s: GraphHealth.Source, setup: MemorySource? = nil) -> String { HealthWords.behind(s, setup: setup) }
  public static func source(_ id: String, label: String) -> String { HealthWords.source(id, label: label) }
  public static func source(_ id: String) -> String { HealthWords.source(id) }

  // MARK: issues (feature: graphs.debug)

  public static func kindTitle(_ k: String) -> String {
    switch k {
    case "stale_source": String(localized: "Sources Behind")
    case "junk_person": String(localized: "Not People")
    case "duplicate": String(localized: "Likely Duplicates")
    case "unnamed_group": String(localized: "Groups Without a Name")
    case "stray_namespace": String(localized: "Memories Outside Any Chat")
    case "bad_date": String(localized: "Wrong Dates")
    default: String(localized: "Other Problems")
    }
  }

  /// What each kind means, under its heading.
  public static func kindHelp(_ k: String) -> String {
    switch k {
    case "stale_source": String(localized: "Sources that brought nothing new for longer than usual.")
    case "junk_person": String(localized: "Entries in your people that are bots, questions or addresses.")
    case "duplicate": String(localized: "Two records that may be the same person.")
    case "unnamed_group": String(localized: "Group chats Суслик knows only by their number.")
    case "stray_namespace": String(localized: "Memories written outside any chat, so a question about a person does not find them.")
    case "bad_date": String(localized: "Facts that end before they start, or are dated far ahead.")
    default: ""
    }
  }

  public static func title(_ i: GraphIssue) -> String {
    switch (i.kind, i.subject) {
    case ("junk_person", .person(let p)): return String(localized: "«\(p.name)» is listed as a person")
    case ("duplicate", .pair(let a, let b)): return String(localized: "«\(a.name)» and «\(b.name)» may be one person")
    case ("unnamed_group", .group(_, _, let suggested)):
      // Its chat number means nothing to him: a group with no name is called that until he names it.
      return suggested.map { String(localized: "A group with no name is probably «\($0)»") } ?? String(localized: "A group with no name")
    case ("stray_namespace", .namespace(_, let n, _)): return String(localized: "\(memories(n)) outside any chat")
    case ("stale_source", .source(let id, _, _, let newest)):
      return newest.map { String(localized: "\(source(id)): nothing newer than \(day($0))") } ?? i.title
    case ("bad_date", .fact(_, let fact, _, _, _)) where !fact.isEmpty: return fact
    default: return i.title
    }
  }

  /// What the graph stores, counted as he would say it: "3 memories".
  public static func memories(_ n: Int) -> String { String(localized: "\(n) memories") }

  public static func action(_ a: GraphIssue.Action) -> String {
    switch a.kind {
    case "open": String(localized: "Open")
    case "rename": String(localized: "Rename…")
    case "merge": String(localized: "Same Person")
    case "different": String(localized: "Different People")
    case "ask": String(localized: "Ask Суслик")
    case "not_person", "hide": String(localized: "Not a Person")
    case "name": String(localized: "Name It")
    case "fix_date": String(localized: "Fix Date…")
    case "remove": String(localized: "Remove…")
    case "fine": String(localized: "Keep as Is")
    default: a.label
    }
  }
}

extension GraphText {
  /// The hover card for a dot, a tie or a circle: who or what it is, then why it is here (its strongest evidence).
  public static func tooltip(_ pick: GraphPick, in a: GraphAnswer) -> [String] {
    switch pick {
    case .node(let id):
      guard let n = a.node(id) else { return [] }
      var out = [n.kind == .you ? String(localized: "You") : n.name]
      if a.ranked {
        // His circles (their own first), when he was last in touch, what puts them there.
        let cs = n.meta.circles.compactMap { a.circle($0)?.label }
        if !cs.isEmpty { out.append(cs.joined(separator: " · ")) }
        if let l = n.meta.last { out.append(String(localized: "In touch \(day(l))")) }
        out.append(contentsOf: sorted(n.evidence).prefix(2).map(line))
        return out
      }
      if let s = subtitle(n, in: a), s != out[0] { out.append(s) }
      if !n.evidence.isEmpty {
        out.append(contentsOf: sorted(n.evidence).prefix(2).map(line))
      } else {
        // Its tie to each subject (him, them), in a line each.
        for s in a.nodes where (s.focus || s.kind == .you) && s.id != n.id {
          guard let e = a.edges.first(where: { $0.touches(n.id) && $0.touches(s.id) }), let first = evidence(e).first else { continue }
          out.append((s.kind == .you ? String(localized: "With you") : s.name) + ": " + first)
        }
        if out.count < 3, let d = n.detail { out.append(d) }
      }
      if n.kind == .meeting, n.name != n.label, !out.contains(n.name) { out.insert(n.name, at: 1) }
      return out
    case .group(let id):
      guard let g = a.groups.first(where: { ($0.circle ?? $0.id) == id }) else { return [] }
      var out = [circleTitle(g)]
      if let t = circleSubtitle(g) { out.append(t) }
      out.append(circleKind(g))
      if let n = g.size { out.append(people(n)) }
      out.append(contentsOf: sorted(g.evidence).prefix(2).map(line))
      return out
    case .edge(let id):
      guard let e = a.edges.first(where: { $0.id == id }) else { return [] }
      let name: (String) -> String = { i in a.node(i).map { $0.kind == .you ? String(localized: "You") : $0.name } ?? i }
      return [name(e.source) + " — " + name(e.target), strength(e.strong)] + evidence(e).prefix(3)
    }
  }
}
