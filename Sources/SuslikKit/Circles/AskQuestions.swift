import CirclesCore
import Foundation

// The Questions tab's own work (design 07, 07b; suslik-android#65): Send of what Suslik wrote, the cards he declined,
// and the trips Suslik found with their "Not right?".
extension CirclesModel {
  /// The cards he declined: the server's while it keeps them (`declined`), then the ones declined here while the app
  /// runs; each once.
  public var declinedCards: [AskCard] {
    let listed = cards.filter { $0.verified && $0.wasDeclined }
    return listed + declinedHere.values.filter { d in !cards.contains { $0.ask == d.ask } }.sorted { $0.receivedAt > $1.receivedAt }
  }

  /// What became of Send on what Suslik wrote.
  public enum SuggestionSent: Equatable, Sendable {
    /// Signed and on its way.
    case sent
    /// draft-check held it, with this verdict: its own screen opens at once and says why (as Android's afterCheck), and
    /// only that screen's button sends it (`second: true`).
    case held(Verdict)
    /// Not sent: the notice says why.
    case notSent
  }

  /// Send on a card that shows what Suslik wrote: exactly that text as his own words (`kind: owner`), draft-checked
  /// first (suslik#245): its text leaf signed and posted, the verdict awaited, then the decision signed with it. A held
  /// verdict signs nothing here.
  public func sendSuggestion(_ c: AskCard) async -> SuggestionSent {
    guard canApprove, case .suggestion(let text) = c.cardSend, sendingHere.insert(c.ask).inserted else { return .notSent }
    defer { sendingHere.remove(c.ask) }
    switch await checkOwnerBody(c, text: text, lang: c.editLang) {
    case .checking(let t) where Array(t.unicodeScalars) == Array(text.unicodeScalars): break
    case .refused(let why):
      notice = Notice(text: why, bad: true)
      return .notSent
    case .checking, .proposed:
      notice = Notice(text: local("card.failed"), bad: true)
      return .notSent
    case .failed: return .notSent
    }
    var v: Verdict?
    for _ in 0..<30 where v == nil {
      v = await verdict(c, body: text)
      if v == nil { try? await Task.sleep(for: suggestionPoll) }
    }
    guard let v, v.cls != "failed" else {
      notice = Notice(text: word("checkFailed"), bad: true)
      return .notSent
    }
    if v.held { return .held(v) }
    // the card he tapped is the card signed: one drawn again since says it changed, and nothing goes
    guard current(c).cardSHA256 == c.cardSHA256 else {
      notice = Notice(text: word("result.changed"), bad: true)
      return .notSent
    }
    return await sendOwner(c, body: text, verdict: v) ? .sent : .notSent
  }

  /// How often Send asks draft-check for its verdict.
  var suggestionPoll: Duration { .seconds(1) }

  // MARK: trips Suslik found (suslik#247)

  /// A trip Suslik found in his calendar and notes, as the settings answer lists it (`trips`, a `tf_` id and no content
  /// of his), with where and when as he reads them.
  public struct FoundTrip: Identifiable, Equatable, Sendable {
    public let id: String
    public let from: String
    public let to: String
    public let country: String
    /// The city it names, else the country's name in his language.
    public let place: String
    /// Its days in the app's short style ("21–27 Dec").
    public let days: String
    /// found.from.<source>: calendar, notes or calendar_notes; nil when the row does not say.
    public let source: String?
    /// Told to no one (its days show as busy): the row's own line says so.
    public let held: Bool
    public let line: String?
  }

  /// Whether [id] names a trip Suslik found itself (`tf_` and the hash of its evidence), not one of his.
  nonisolated static func foundTripID(_ id: String) -> Bool {
    id.count == 35 && id.hasPrefix("tf_") && id.dropFirst(3).allSatisfy { "0123456789abcdef".contains($0) }
  }

  /// The trips Suslik found, from the settings answer; one whose days or place can't be read is not shown.
  public var foundTrips: [FoundTrip] {
    (settingsAnswer?["trips"]?.array ?? []).compactMap { t in
      guard let id = t["id"]?.string, Self.foundTripID(id), t["sha"].map({ $0.isNull }) ?? true,
        let from = t["from"]?.string, let to = t["to"]?.string, let country = t["country"]?.string,
        let place = foundPlace(country: country, city: t["city"]?.string), let days = span(from, to)
      else { return nil }
      let sources = Set(t["sources"]?.array?.compactMap(\.string) ?? [])
      let source: String? = sources.isSuperset(of: ["calendar", "notes"]) ? "calendar_notes" : sources.contains("calendar") ? "calendar"
        : sources.contains("notes") ? "notes" : nil
      return FoundTrip(id: id, from: from, to: to, country: country, place: place, days: days, source: source,
                       held: t["state"]?.string == "held", line: ServerLine.filled(t).flatMap { OneLine.clean($0) })
    }
  }

  /// "You're in Varmond, 21–27 Dec (from your calendar)."
  public func foundLine(_ t: FoundTrip) -> String {
    let from = t.source.map { word("found.from.\($0)") }.flatMap { $0.isEmpty ? nil : $0 }
    let w = from == nil ? word("found.trip") : word("found.trip.from")
    return w.replacingOccurrences(of: "{place}", with: t.place).replacingOccurrences(of: "{dates}", with: t.days)
      .replacingOccurrences(of: "{from}", with: from ?? "")
  }

  /// Who is told of it: the server's own line for one held back, else found.told.
  public func foundTold(_ t: FoundTrip) -> String {
    if t.held, let l = t.line { return l }
    return word("found.told").replacingOccurrences(of: "{place}", with: t.place)
  }

  /// Where a found trip is, as he reads it: its city, else its country (ISO 3166-1 alpha-2) by name in his language.
  func foundPlace(country: String, city: String?) -> String? {
    if let c = city.flatMap({ OneLine.clean($0) }), !c.isEmpty { return c }
    guard country.count == 2, country.allSatisfy({ $0.isASCII && $0.isUppercase }) else { return nil }
    let name = Locale(identifier: words["lang"] ?? local.lang).localizedString(forRegionCode: country)
    return name.flatMap { $0.isEmpty || $0 == country ? nil : $0 }
  }

  /// Days [from]..[to] (YYYY-MM-DD) in the app's short style (design 07b): "21–27 Dec", "28 Dec–3 Jan", one day once,
  /// the year only where it is not this year's ("8–12 Jan 2027"); desk-core's date words. nil when either is no day.
  func span(_ from: String, _ to: String) -> String? {
    func ymd(_ s: String) -> (y: Int, m: Int, d: Int)? {
      let p = s.split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
      guard p.count == 3, (1...12).contains(p[1]), (1...31).contains(p[2]) else { return nil }
      return (p[0], p[1], p[2])
    }
    guard let a = ymd(from), let b = ymd(to), from <= to, let year = Int(today().prefix(4)) else { return nil }
    func short(_ x: (y: Int, m: Int, d: Int), year: Bool) -> String {
      let month = word("date.month.\(x.m)")
      return word(year ? "date.day_year" : "date.day").replacingOccurrences(of: "{day}", with: String(x.d))
        .replacingOccurrences(of: "{month}", with: month).replacingOccurrences(of: "{year}", with: String(x.y))
    }
    let end = short(b, year: b.y != year)
    if from == to { return When.unbreakable(end) }
    let start = a.y == b.y && a.m == b.m ? String(a.d) : short(a, year: a.y != b.y && a.y != year)
    return When.unbreakable(word("date.range").replacingOccurrences(of: "{from}", with: start).replacingOccurrences(of: "{to}", with: end))
  }

  /// "Not right?" under a trip Suslik found: his word on those days, so no circle is told of it. A deleted trip.confirm
  /// of its id with no content and no contours, naming its days and country (the id changes with the evidence; his
  /// word on those days does not).
  @discardableResult
  public func notRight(_ t: FoundTrip) async -> Bool {
    guard canApprove, Self.foundTripID(t.id) else { return false }
    let obj = "trip:\(t.id)"
    let leaf = Envelope.changeLeaf(chain: "release", op: "trip.confirm", obj: obj, baseVersion: ledger.version("release", obj),
                                   body: ["trip": .text(t.id), "sha": .null, "contours": [], "deleted": true,
                                          "from": .text(t.from), "to": .text(t.to), "country": .text(t.country)])
    let line = "\(t.place), \(t.days). \(word("trip.notRight.sign"))"
    let done = await signedWrite(op: "trip.confirm", leaves: [leaf], path: "api/v1/circles/changes", target: t.id, reason: line) != nil
    await loadSettings()
    return done
  }
}
