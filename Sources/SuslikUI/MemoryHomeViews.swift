import SwiftUI
import SuslikKit

// feature: memory.page
/// The one row of the Memory page, its Details and its review screens (Mac and iPhone alike): a symbol in its colour,
/// a title over its lines (wrapped, never cut, unless the row says how many lines it shows), an optional bar, a quiet
/// word after its title, and a chevron when a click opens something. A row without a symbol starts at the card's edge.
/// Every row on these screens is this one; none draws its own (MemoryHomeGuardTests).
public struct MemoryRow: View {
  public var symbol: String?
  public var tint: Color
  public var title: String
  public var detail: String?
  /// The most lines of the detail (nil: all of it).
  public var detailLines: Int?
  /// A quiet word at the end of the title's line ("Likely").
  public var note: String?
  public var bar: Double?
  public var opens = false
  public var titleTone: SecretsBadge.Tone? = nil
  public var probe: String

  public var body: some View {
    HStack(alignment: .top, spacing: 12) {
      // The state's colour on its symbol, as the sources' rows mark theirs (no tile of its own: GraphsComponentGuardTests).
      if let symbol {
        Image(systemName: symbol)
          .font(.system(size: 17, weight: .medium))
          .symbolRenderingMode(.hierarchical)
          .foregroundStyle(tint)
          .frame(width: 28, height: 24)
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(title)
            .font(.body.weight(.medium))
            .foregroundStyle(titleTone == .bad ? SecretsBadge.badText : Color.primary)
            .fixedSize(horizontal: false, vertical: true)
            .contrastProbe("\(probe) title")
          if let note {
            Spacer(minLength: 0)
            Text(note).font(.callout).foregroundStyle(SecretsBadge.quietText).lineLimit(1).fixedSize().contrastProbe("\(probe) note")
          }
        }
        if let bar { ProgressView(value: bar).progressViewStyle(.linear).padding(.vertical, 2) }
        if let detail, !detail.isEmpty {
          Text(detail)
            .font(.callout)
            .foregroundStyle(SecretsBadge.quietText)
            .lineLimit(detailLines)
            .fixedSize(horizontal: false, vertical: true)
            .contrastProbe("\(probe) detail")
        }
      }
      Spacer(minLength: 4)
      if opens {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 6)
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  public init(symbol: String?, tint: Color = MemoryRow.grey, title: String, detail: String? = nil, detailLines: Int? = nil, note: String? = nil,
              bar: Double? = nil, opens: Bool = false, titleTone: SecretsBadge.Tone? = nil, probe: String) {
    self.symbol = symbol; self.tint = tint; self.title = title; self.detail = detail; self.detailLines = detailLines; self.note = note
    self.bar = bar; self.opens = opens; self.titleTone = titleTone; self.probe = probe
  }

  public static let green = Color(red: 0.30, green: 0.69, blue: 0.31)
  public static let blue = Color(red: 0.20, green: 0.56, blue: 0.93)
  public static let amber = Color(red: 0.96, green: 0.64, blue: 0.23)
  public static let red = Color(red: 0.90, green: 0.28, blue: 0.30)
  public static let grey = Color(red: 0.56, green: 0.60, blue: 0.64)
  public static let purple = Color(red: 0.55, green: 0.42, blue: 0.88)

  public static func tint(_ t: MemoryHome.Tone) -> Color {
    switch t { case .ok: green; case .working: blue; case .paused: amber; case .problem: red; case .off: grey }
  }

  public static func symbol(_ t: MemoryHome.Tone) -> String {
    switch t {
    case .ok: "checkmark.icloud"
    case .working: "icloud.and.arrow.down"
    case .paused: "pause.circle"
    case .problem: "exclamationmark.icloud"
    case .off: "icloud"
    }
  }

  public static func needSymbol(_ kind: String) -> String {
    switch kind {
    case "duplicate": "person.2"
    case "junk_person": "person.crop.circle.badge.xmark"
    case "bad_date": "calendar.badge.exclamationmark"
    default: "exclamationmark.triangle"
    }
  }
}

/// A card of rows, each a button when it opens something, divided as a list is: the page's cards are all this one.
public struct MemoryRows<Item: Identifiable, Row: View>: View {
  public let items: [Item]
  /// Its rows have a symbol: the lines between them start under the words.
  public var symbols = true
  public var tap: ((Item) -> Void)?
  @ViewBuilder public let row: (Item) -> Row

  public var body: some View {
    GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(items) { item in
          if item.id != items.first?.id { Divider().padding(.leading, symbols ? 52 : 12) }
          if let tap {
            Button { tap(item) } label: { row(item) }.buttonStyle(.plain)
          } else {
            row(item)
          }
        }
      }
    }
  }

  public init(_ items: [Item], symbols: Bool = true, tap: ((Item) -> Void)? = nil, @ViewBuilder row: @escaping (Item) -> Row) {
    self.items = items; self.symbols = symbols; self.tap = tap; self.row = row
  }
}

/// A heading over a part of the page, as the other pages head theirs.
public struct MemoryHeading: View {
  public let text: String
  public var body: some View {
    Text(text).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader).contrastProbe("memory heading \(text)")
  }
  public init(_ text: String) { self.text = text }
}

/// The page's top: is memory working, what does it know, and Ask.
public struct MemoryHomeTop: View {
  public let status: MemoryHome.Status
  public let knows: MemoryHome.Knows?
  public var openStatus: () -> Void
  /// What Suslik knows, card by card (feature: memory.cards).
  public var openCards: () -> Void
  public var ask: () -> Void

  private enum Part: String, Identifiable { case status, knows, ask; var id: String { rawValue } }

  public var body: some View {
    MemoryRows([Part.status] + (knows == nil ? [] : [.knows]) + [.ask], tap: { p in
      switch p { case .status: openStatus(); case .knows: knows?.cards == true ? openCards() : openStatus(); case .ask: ask() }
    }) { p in
      switch p {
      case .status:
        MemoryRow(symbol: MemoryRow.symbol(status.tone), tint: MemoryRow.tint(status.tone), title: status.title, detail: status.detail,
                  bar: status.bar, opens: true, titleTone: status.tone == .problem ? .bad : nil, probe: "memory status")
      case .knows:
        MemoryRow(symbol: "brain", tint: MemoryRow.purple, title: knows?.title ?? "", detail: knows?.from, detailLines: knows?.cards == true ? 1 : nil,
                  opens: true, probe: "memory knows")
      case .ask:
        MemoryRow(symbol: "magnifyingglass", tint: MemoryRow.blue, title: MemoryHome.askTitle, detail: MemoryHome.askHint, opens: true, probe: "memory ask")
      }
    }
  }

  public init(status: MemoryHome.Status, knows: MemoryHome.Knows?, openStatus: @escaping () -> Void, openCards: @escaping () -> Void,
              ask: @escaping () -> Void) {
    self.status = status; self.knows = knows; self.openStatus = openStatus; self.openCards = openCards; self.ask = ask
  }
}

/// What needs him: one row each, a count first; none: "Nothing needs you".
public struct MemoryNeeds: View {
  public let needs: [MemoryHome.Need]
  public var open: (MemoryHome.Need) -> Void

  private struct Nothing: Identifiable { var id: String { "nothing" } }

  public var body: some View {
    if needs.isEmpty {
      MemoryRows([Nothing()]) { _ in
        MemoryRow(symbol: "checkmark", tint: MemoryRow.green, title: MemoryHome.nothingNeedsYou, probe: "memory nothing")
      }
    } else {
      MemoryRows(needs, tap: open) { n in
        MemoryRow(symbol: n.isReview ? MemoryRow.needSymbol(n.kind) : "exclamationmark.triangle", tint: n.isReview ? MemoryRow.amber : MemoryRow.red,
                  title: n.title, detail: n.detail, opens: true, probe: "memory need \(n.kind)")
      }
    }
  }

  public init(_ needs: [MemoryHome.Need], open: @escaping (MemoryHome.Need) -> Void) {
    self.needs = needs; self.open = open
  }
}

/// The Details row at the page's foot.
public struct MemoryDetailsRow: View {
  public var open: () -> Void
  private struct One: Identifiable { var id: String { "details" } }
  public var body: some View {
    MemoryRows([One()], tap: { _ in open() }) { _ in
      MemoryRow(symbol: "chart.bar", tint: MemoryRow.grey, title: MemoryHome.detailsTitle, detail: MemoryHome.detailsHint, opens: true, probe: "memory details")
    }
  }
  public init(open: @escaping () -> Void) { self.open = open }
}

/// Details' numbers: each group a heading and its rows, each number said as a phrase with what it means.
public struct MemoryNumbers: View {
  public let groups: [MemoryHome.Group]
  public var body: some View {
    ForEach(groups) { g in
      VStack(alignment: .leading, spacing: 10) {
        MemoryHeading(g.title)
        MemoryRows(g.counts) { c in
          MemoryRow(symbol: Self.symbol(c.key), tint: MemoryRow.grey, title: c.title, detail: c.about, probe: "memory count \(c.key)")
        }
      }
    }
  }
  static func symbol(_ key: String) -> String {
    switch key {
    case "episodes": "bubble.left.and.bubble.right"
    case "entities": "tag"
    case "facts": "brain"
    case "active", "people": "person"
    case "merged": "person.2"
    case "ended", "pastPlans": "clock.arrow.circlepath"
    default: "chart.bar"
    }
  }
  public init(_ groups: [MemoryHome.Group]) { self.groups = groups }
}

/// The Ask sheet: a name or a topic, then a new chat with the question written for him to send.
public struct MemoryAskPrompt: View {
  @State private var about = ""
  public var send: (String) -> Void
  public var cancel: () -> Void
  public var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(MemoryHome.askTitle).font(.headline)
      TextField(MemoryHome.askHint, text: $about).textFieldStyle(.roundedBorder).onSubmit(go)
      Text("Suslik opens a new chat with the question. You read it and send it.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
        Button("Ask", action: go).keyboardShortcut(.defaultAction).disabled(about.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
    .padding(20)
    .frame(minWidth: 320, idealWidth: 420)
  }
  private func go() {
    let t = about.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    send(MemoryHome.askPrompt(t))
  }
  public init(send: @escaping (String) -> Void, cancel: @escaping () -> Void) { self.send = send; self.cancel = cancel }
}
