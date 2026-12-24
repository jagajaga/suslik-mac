import SwiftUI
import SuslikKit

// feature: memory.cards
/// Memory ▸ What Suslik knows (Mac and iPhone alike): the subjects, a row each, or why there are none.
public struct MemorySubjectsView: View {
  /// nil: not answered yet.
  public let cards: MemoryCards?
  /// Why there is no answer (the server away and nothing kept).
  public var problem: String?
  public var open: (MemoryCards.Subject) -> Void

  public var body: some View {
    if let cards, cards.summary != nil {
      MemoryRows(cards.subjects, symbols: false, tap: open) { s in
        MemoryRow(symbol: nil, title: s.title, detail: s.line, opens: true, probe: "memory subject")
      }
    } else if cards != nil {
      Text("Nothing here yet. Suslik works these out from your messages as it reads them.")
        .foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
    } else if let problem {
      Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText)
    } else {
      ProgressView().frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  public init(cards: MemoryCards?, problem: String? = nil, open: @escaping (MemoryCards.Subject) -> Void) {
    self.cards = cards; self.problem = problem; self.open = open
  }
}

/// A subject's cards: what holds now, what ended, and what only looked his; with [search] the ones that say it.
public struct MemorySubjectView: View {
  public let subject: MemoryCards.Subject
  public var search = ""
  public var open: (MemoryCards.Card) -> Void

  public var body: some View {
    let groups = subject.groups(search)
    if groups.isEmpty {
      ContentUnavailableView.search(text: search)
    }
    ForEach(groups) { g in
      VStack(alignment: .leading, spacing: 10) {
        MemoryHeading(g.status.title)
        MemoryRows(g.cards, symbols: false, tap: open) { c in
          MemoryRow(symbol: nil, title: c.name, detail: c.text, detailLines: 2, note: c.doubt, opens: true, probe: "memory card row")
        }
      }
    }
  }

  public init(subject: MemoryCards.Subject, search: String = "", open: @escaping (MemoryCards.Card) -> Void) {
    self.subject = subject; self.search = search; self.open = open
  }
}

/// One card: its name and other names, what is known in full, since and until when, how sure and why, and the messages
/// that show it, each opening where it was written.
public struct MemoryCardPage: View {
  public let card: MemoryCards.Card
  /// Opens a message's suslik:// link.
  public var follow: (String) -> Void

  private struct Message: Identifiable { var id: Int; var quote: MemoryCards.Quote }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        MemoryHeading(card.name).fixedSize(horizontal: false, vertical: true)
        if let also = card.alsoLine {
          Text(also).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("memory card also")
        }
      }
      if !card.text.isEmpty {
        Text(card.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).contrastProbe("memory card text")
      }
    }
    if !card.facts.isEmpty {
      MemoryRows(card.facts, symbols: false) { f in
        MemoryRow(symbol: nil, title: f.title, detail: f.value, probe: "memory card fact")
      }
    }
    if !card.quotes.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        MemoryHeading(String(localized: "Messages"))
        MemoryRows(card.quotes.enumerated().map { Message(id: $0.offset, quote: $0.element) }, symbols: false, tap: { m in
          if let l = m.quote.link { follow(l) }
        }) { m in
          MemoryRow(symbol: nil, title: m.quote.text, detail: m.quote.from, opens: m.quote.link != nil, probe: "memory card message")
        }
      }
    }
  }

  public init(card: MemoryCards.Card, follow: @escaping (String) -> Void) { self.card = card; self.follow = follow }
}
