import Foundation

// feature: memory.cards
/// What Suslik knows about his life, worked out from his messages (GET /api/v1/graphs/cards): the subjects in the
/// server's order, each with its cards, each card with the messages that show it. The server words `since`, `until`
/// and a message's `when`: shown as they are.
public struct MemoryCards: Hashable, Sendable {
  public enum Status: String, Hashable, Sendable, CaseIterable, Identifiable {
    case now, ended, notHis = "not_his"
    public var id: String { rawValue }
    /// A group's header on a subject's page.
    public var title: String {
      switch self {
      case .now: String(localized: "Now")
      case .ended: String(localized: "Ended")
      case .notHis: String(localized: "Not yours")
      }
    }
  }

  public enum Sure: String, Hashable, Sendable {
    case certain, likely, unsure
    public var title: String {
      switch self {
      case .certain: String(localized: "Certain")
      case .likely: String(localized: "Likely")
      case .unsure: String(localized: "Not sure")
      }
    }
  }

  /// A message that shows it: its words, who wrote it, when, and the link that opens it.
  public struct Quote: Hashable, Sendable {
    public var text: String
    public var who: String
    public var when: String
    public var link: String?
    /// "Jan Novak · 2025-03-02 18:40".
    public var from: String { [who, when].filter { !$0.isEmpty }.joined(separator: " · ") }
  }

  public struct Card: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var also: [String]
    public var status: Status
    public var text: String
    public var since: String
    public var until: String
    /// nil: the server does not say.
    public var sure: Sure?
    public var why: String
    public var quotes: [Quote]

    /// "Also called the old bike, велик"; nil without other names.
    public var alsoLine: String? { also.isEmpty ? nil : String(localized: "Also called \(also.joined(separator: ", "))") }
    /// What its row says quietly at its end: only when it is not certain.
    public var doubt: String? { sure == .certain ? nil : sure?.title }

    /// Its Since, Until, How sure and Why, in this order; what the server leaves empty is left out.
    public var facts: [Fact] {
      [(String(localized: "Since"), since), (String(localized: "Until"), until),
       (String(localized: "How sure"), sure?.title ?? ""), (String(localized: "Why"), why)]
        .filter { !$0.1.isEmpty }.map { Fact(title: $0.0, value: $0.1) }
    }

    func matches(_ query: String) -> Bool { ([name, text] + also).contains { $0.localizedStandardContains(query) } }
  }

  public struct Fact: Hashable, Sendable, Identifiable {
    public var title: String
    public var value: String
    public var id: String { title }
  }

  public struct Group: Hashable, Sendable, Identifiable {
    public var status: Status
    public var cards: [Card]
    public var id: Status { status }
  }

  public struct Subject: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var cards: [Card]

    public func count(_ s: Status) -> Int { cards.count { $0.status == s } }

    /// "13 now · 8 ended"; a subject with neither says how many are not his.
    public var line: String {
      let now = count(.now), ended = count(.ended), other = count(.notHis)
      var parts: [String] = []
      if now > 0 { parts.append(String(localized: "\(now.formatted()) now")) }
      if ended > 0 { parts.append(String(localized: "\(ended.formatted()) ended")) }
      if parts.isEmpty, other > 0 { parts.append(String(localized: "\(other.formatted()) not yours")) }
      return parts.joined(separator: " · ")
    }

    /// Now, ended, not his; only the groups with cards, and with [query] only the cards that say it.
    public func groups(_ query: String = "") -> [Group] {
      let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
      return Status.allCases.compactMap { s in
        let list = cards.filter { $0.status == s && (q.isEmpty || $0.matches(q)) }
        return list.isEmpty ? nil : Group(status: s, cards: list)
      }
    }
  }

  public var subjects: [Subject]

  public init(subjects: [Subject]) { self.subjects = subjects }

  public static var title: String { String(localized: "What Suslik knows") }

  /// The Memory page's line: "34 cards: vehicles, home, work" (the row cuts it with …). nil: there are no cards, and the
  /// page is as it is without them.
  public var summary: String? {
    let n = subjects.reduce(0) { $0 + $1.count(.now) + $1.count(.ended) }
    guard n > 0 else { return nil }
    let names = subjects.map { $0.title.lowercased() }.joined(separator: ", ")
    return n == 1 ? String(localized: "1 card: \(names)") : String(localized: "\(n.formatted()) cards: \(names)")
  }

  public func subject(_ id: String) -> Subject? { subjects.first { $0.id == id } }

  /// The subject that has the card [id], and the card.
  public func find(card id: String) -> (subject: Subject, card: Card)? {
    for s in subjects { if let c = s.cards.first(where: { $0.id == id }) { return (s, c) } }
    return nil
  }

  static func parse(_ d: Data) throws -> MemoryCards {
    MemoryCards(subjects: try J.parse(d)["subjects"].array.compactMap { s in
      guard let id = s["id"].str else { return nil }
      let cards = s["cards"].array.compactMap(Card.init)
      return cards.isEmpty ? nil : Subject(id: id, title: s["title"].str ?? id, cards: cards)
    })
  }
}

extension MemoryCards.Card {
  /// nil without an id, a name or a status this app knows.
  init?(_ j: J) {
    guard let id = j["id"].str, let name = j["name"].str, let status = MemoryCards.Status(rawValue: j["status"].string) else { return nil }
    self.init(id: id, name: name, also: j["also"].array.compactMap(\.str), status: status, text: j["text"].str ?? "",
              since: j["since"].str ?? "", until: j["until"].str ?? "", sure: MemoryCards.Sure(rawValue: j["sure"].string),
              why: j["why"].str ?? "", quotes: j["quotes"].array.compactMap { q in
                q["text"].str.map { MemoryCards.Quote(text: $0, who: q["who"].str ?? "", when: q["when"].str ?? "", link: q["link"].str) }
              })
  }
}

public extension SectionsBackend {
  /// The cards; none from a server that has no such view (an older one, one not set up, another account), as from one
  /// that has not written any: the Memory page then says nothing of them.
  func graphCards() async throws -> MemoryCards {
    do { return try MemoryCards.parse(try await sectionsData("GET", "api/v1/graphs/cards", query: [], body: nil)) }
    catch let e as GatewayError where [403, 404, 501].contains(e.status) { return MemoryCards(subjects: []) }
  }
}

public extension GraphProblem {
  /// Why the cards are not there, in a line.
  var words: String {
    switch self {
    case .offline: Freshness.text(.offline)
    case .restarting: String(localized: "Memory is restarting")
    case .notSetUp: String(localized: "This is not set up on the server.")
    case .notOwner: String(localized: "Only the owner can see this.")
    case .failed(let m), .unknownPerson(let m), .ambiguous(let m, _), .other(let m): m
    }
  }
}
