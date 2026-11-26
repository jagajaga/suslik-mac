import SwiftUI
import SuslikKit

// feature: chat.cards
/// An interactive card under a bot reply (buttons, choice, checklist, form, confirm): one component wherever a card
/// shows (the chat's list, Quick Ask). Open, it is shown whole in the message, no inner scroll and no fade; a long
/// checklist shows its first rows and "Show all 24", unfolding the rest in the card (CardFold). Answered once (here,
/// on the phone, or in Telegram), it is compact: its title and "✓ answer · time", and a checklist can show its list
/// again, read-only.
public struct CardView: View {
  public let card: Card
  public let chatId: Int64
  public let store: Store
  @State private var option: String?
  @State private var checked: Set<String> = []
  @State private var values: [String: JSONValue] = [:]
  @State private var problem: String?
  @State private var started = false
  @Environment(\.openURL) private var openURL
  /// The chat list's own fold: it keeps the card where he is looking while the row changes height.
  @Environment(\.cardFold) private var foldInList
  @Environment(\.measuringParts) private var measuring

  private var open: Bool { card.isOpen }
  private var sending: Bool { store.answering.contains(card.id) }
  private var unfolded: Bool { CardFolds.shared.isUnfolded(card) }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(card.title).font(.headline).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
          // The card's text (a draft reply, a summary) can be copied whole, open or answered (owner, 2026-11-19:
          // "let me copy what is in the reply field").
          if let t = card.text, !t.isEmpty {
            Button { CardView.copy(t) } label: { Image(systemName: "doc.on.doc") }
              .buttonStyle(.borderless).foregroundStyle(.secondary)
              .help(String(localized: "Copy Text"))
              .accessibilityLabel(String(localized: "Copy Text"))
          }
        }
        if open, let t = card.text, !t.isEmpty {
          Text(Markdown.inline(t)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
        if let a = card.answer { answered(a).padding(.top, 2) }
      }
      if open {
        switch card.kind {
        case "choice": choice
        case "checklist": checklist
        case "form": form
        case "confirm": EmptyView()
        default: openButtons
        }
        if card.kind != "buttons" { actions }
        if let problem { Label(problem, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red) }
      } else if CardFold.folds(card) {
        // Answered: what was ticked, on request, read-only.
        items(readOnly: true)
      }
    }
    .padding(14)
    .frame(maxWidth: 560, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.04)))
    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CardView.space)) } action: { r in
      if !measuring { CardView.frames[card.id] = r }
    }
    .onAppear(perform: start)
  }

  /// The card's text as plain text on the pasteboard (its Markdown marks dropped, as it reads on screen).
  public static func copy(_ text: String) {
    Platform.copy(plainText(text))
  }

  public static func plainText(_ text: String) -> String { String(Markdown.inline(text).characters) }

  /// The coordinate space the chat's row parts name, and where each card was last drawn in it (the layout tests).
  public static let space = "rowParts"
  public static var frames: [String: CGRect] = [:]

  // MARK: kinds

  private var openButtons: some View {
    FlowRow(spacing: 8) {
      ForEach(card.options) { o in
        Button {
          if let u = o.url, let url = URL(string: u) { openURL(url) } else { send(CardReply(action: "option", option: o.id)) }
        } label: {
          HStack(spacing: 5) {
            Text(o.label)
            if o.url != nil { Image(systemName: "arrow.up.right").font(.caption) }
          }
          .padding(.horizontal, 4)
        }
        .modifier(OptionStyle(style: o.style))
        .buttonBorderShape(.capsule)
        .disabled(sending && o.url == nil)
      }
    }
  }

  private var choice: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(card.options) { o in
        Button { option = o.id; problem = nil } label: {
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: option == o.id ? "largecircle.fill.circle" : "circle")
              .foregroundStyle(option == o.id ? Color.accentColor : .secondary).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
              Text(o.label).fixedSize(horizontal: false, vertical: true)
              if let d = o.description { Text(d).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
          }
          .padding(.vertical, 6).padding(.horizontal, 8)
          .background(RoundedRectangle(cornerRadius: 10).fill(option == o.id ? Color.accentColor.opacity(0.1) : .clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sending)
      }
    }
  }

  private var checklist: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("\(checked.count) of \(card.items.count) selected").font(.callout).foregroundStyle(.secondary)
        Spacer()
        Button("Select All") { checked = Set(card.items.map(\.id)); problem = nil }.buttonStyle(.borderless).foregroundStyle(Color.accentColor)
        Button("None") { checked = []; problem = nil }.buttonStyle(.borderless).foregroundStyle(Color.accentColor)
      }
      items(readOnly: false)
    }
  }

  /// The checklist's rows, every one at its full height: the first ones while folded, then the fold row ("Show all 24",
  /// "Show the list (24)", "Show less"). [readOnly]: an answered card's list, its ticks as they were sent.
  private func items(readOnly: Bool) -> some View {
    let shown = CardFold.shownItems(card, unfolded: unfolded)
    let rows = Array(card.items.prefix(shown))
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(rows) { item in
        if item.id != rows.first?.id || readOnly { Divider() }
        itemRow(item, readOnly: readOnly)
      }
      if let t = CardFold.toggle(card, unfolded: unfolded) {
        Divider()
        foldRow(t)
      }
    }
  }

  private func itemRow(_ item: CardItem, readOnly: Bool) -> some View {
    Toggle(isOn: Binding(get: { checked.contains(item.id) }, set: { on in
      if on { checked.insert(item.id) } else { checked.remove(item.id) }
      problem = nil
    })) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 1) {
          Text(item.label).fixedSize(horizontal: false, vertical: true)
          if let d = item.detail { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
        }
        Spacer(minLength: 8)
        if let m = item.meta { Text(m).font(.caption).foregroundStyle(.secondary) }
      }
    }
    .choiceToggle()
    // Read-only without the disabled look: what was sent stays as legible as the card was.
    .allowsHitTesting(!readOnly)
    .disabled(!readOnly && sending)
    .padding(.vertical, 5)
  }

  private func foldRow(_ t: CardFold.Toggle) -> some View {
    Button(action: fold) {
      HStack(spacing: 6) {
        Image(systemName: t == .showLess ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold))
          .frame(width: 14)
        switch t {
        case .showAll(let n): Text("Show all \(n)")
        case .showList(let n): Text("Show the list (\(n))")
        case .showLess: Text("Show less")
        }
        Spacer(minLength: 0)
      }
      .foregroundStyle(Color.accentColor)
      .padding(.vertical, 7)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func fold() {
    if let foldInList { foldInList(card) } else { CardFolds.shared.toggle(card) }
  }

  private var form: some View {
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
      ForEach(card.fields) { f in
        GridRow {
          Text(f.required ? f.label : String(localized: "\(f.label) (optional)")).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
          field(f)
        }
      }
    }
    .disabled(sending)
  }
  @ViewBuilder private func field(_ f: CardField) -> some View {
    switch f.type {
    case "toggle":
      Toggle("", isOn: Binding(get: { values[f.id] == .bool(true) }, set: { values[f.id] = .bool($0) })).labelsHidden().toggleStyle(.switch)
    case "number":
      TextField(f.placeholder ?? "", value: Binding(get: { if case .number(let n) = values[f.id] { n } else { nil } },
                                                   set: { values[f.id] = $0.map(JSONValue.number) ?? .null }), format: .number)
        .textFieldStyle(.roundedBorder).frame(maxWidth: 160)
    case "date", "time", "datetime":
      DatePicker("", selection: Binding(get: { CardDates.parse(values[f.id]?.string, type: f.type) ?? Date() },
                                        set: { values[f.id] = .string(CardDates.format($0, type: f.type)) }),
                 displayedComponents: f.type == "date" ? [.date] : f.type == "time" ? [.hourAndMinute] : [.date, .hourAndMinute])
        .labelsHidden().fieldDatePicker()
    default:
      TextField(f.placeholder ?? "", text: Binding(get: { values[f.id]?.string ?? "" }, set: { values[f.id] = .string($0); problem = nil }),
                axis: f.multiline ? .vertical : .horizontal)
        .lineLimit(f.multiline ? 3...6 : 1...1)
        .textFieldStyle(.roundedBorder)
    }
  }

  // MARK: actions and answer

  @ViewBuilder private var actions: some View {
    if open {
      HStack(spacing: 8) {
        if card.kind == "form" || card.kind == "confirm" || card.cancel != nil {
          Button { send(CardReply(action: "cancel")) } label: { Text(card.cancelLabel).padding(.horizontal, 4) }.buttonStyle(.bordered).tint(.primary)
        }
        Button {
          send(CardReply(action: "submit", option: card.kind == "choice" ? option : nil, selected: card.items.filter { checked.contains($0.id) }.map(\.id),
                         values: values))
        } label: {
          HStack(spacing: 6) {
            if sending { ProgressView().controlSize(.small) }
            Text(verbatim: card.kind == "checklist" ? "\(card.submitLabel) \(checked.count)" : card.submitLabel)
          }
          .padding(.horizontal, 4)
        }
        .buttonStyle(.borderedProminent)
        .tint(card.danger ? .red : .accentColor)
      }
      // Capsules, as a card's option buttons are ("Book it"): "Archive 3" was the one square-cornered button of the
      // cards (Looks run 43946103820, 4-checklist beside 5-buttons-photo).
      .buttonBorderShape(.capsule)
      .disabled(sending)
    }
  }

  /// "✓ Набросать 4 из 24 · 11:52": the answer, then where (Telegram) and when, lighter.
  private func answered(_ a: CardAnswer) -> some View {
    let cancelled = CardAnswerLine.cancelled(a)
    var tail = ""
    if a.via == "telegram" { tail += " " + String(localized: "· in Telegram") }
    let when = CardAnswerLine.when(a.at)
    if !when.isEmpty { tail += " · " + when }
    return HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: cancelled ? "xmark" : "checkmark").font(.callout.weight(.bold))
        .foregroundStyle(cancelled ? Color.secondary : Color.accentColor)
      (Text(CardAnswerLine.text(a)).fontWeight(.medium) + Text(tail).foregroundStyle(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
    .font(.callout)
  }

  private func start() {
    guard !started else { return }
    started = true
    if let a = card.answer {
      option = a.option
      checked = Set(a.selected ?? [])
      values = a.values ?? [:]
    } else {
      checked = card.suggested
      for f in card.fields { if let v = f.value { values[f.id] = v } else if f.type == "toggle" { values[f.id] = .bool(false) } }
    }
  }

  private func send(_ r: CardReply) {
    problem = card.problem(with: r)
    guard problem == nil else { return }
    Task { problem = await store.answer(card: card, in: chatId, with: r) }
  }

  public init(card: Card, chatId: Int64, store: Store) {
    self.card = card
    self.chatId = chatId
    self.store = store
  }
}

/// Primary and danger options in the accent colour or red, the rest neutral.
private struct OptionStyle: ViewModifier {
  public let style: String
  public func body(content: Content) -> some View {
    if style != "default" {
      content.buttonStyle(.borderedProminent).tint(style == "danger" ? .red : .accentColor)
    } else {
      // Neutral: the app-wide accent tint would otherwise paint every option like the primary one.
      content.buttonStyle(.bordered).tint(.primary)
    }
  }
}

public enum CardDates {
  public static func format(_ d: Date, type: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = type == "date" ? "yyyy-MM-dd" : type == "time" ? "HH:mm" : "yyyy-MM-dd'T'HH:mm"
    return f.string(from: d)
  }
  public static func parse(_ s: String?, type: String) -> Date? {
    guard let s else { return nil }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = type == "date" ? "yyyy-MM-dd" : type == "time" ? "HH:mm" : "yyyy-MM-dd'T'HH:mm"
    return f.date(from: s)
  }
}

/// Buttons that wrap onto the next line when the row is full (Telegram's inline keyboard).
public struct FlowRow: Layout {
  public var spacing: CGFloat = 8
  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews)
    return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
  }
  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for row in arrange(width: bounds.width, subviews) {
      var x = bounds.minX
      for i in row.items {
        let s = subviews[i].sizeThatFits(.unspecified)
        subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
        x += s.width + spacing
      }
      y += row.height + spacing
    }
  }
  private func arrange(width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
    var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
    var cur: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
    for i in subviews.indices {
      let s = subviews[i].sizeThatFits(.unspecified)
      if !cur.items.isEmpty && cur.width + spacing + s.width > width { rows.append(cur); cur = ([], 0, 0) }
      cur.width += (cur.items.isEmpty ? 0 : spacing) + s.width
      cur.height = max(cur.height, s.height)
      cur.items.append(i)
    }
    if !cur.items.isEmpty { rows.append(cur) }
    return rows
  }

  public init(spacing: CGFloat = 8) {
    self.spacing = spacing
  }
}

extension EnvironmentValues {
  /// How a card's fold row unfolds or folds it where it is shown (the chat list keeps the card in place); nil: the card
  /// toggles itself.
  @Entry public var cardFold: ((Card) -> Void)? = nil
  /// The parts are being measured off screen, not drawn.
  @Entry public var measuringParts = false
}
