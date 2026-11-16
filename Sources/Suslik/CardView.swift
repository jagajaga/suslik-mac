import SwiftUI
import SuslikKit

// feature: chat.cards
/// An interactive card under a bot reply (buttons, choice, checklist, form, confirm). Answered once; then it shows
/// the answer, wherever it was given (here, the phone, or Telegram).
struct CardView: View {
  let card: Card
  let chatId: Int64
  let store: Store
  @State private var option: String?
  @State private var checked: Set<String> = []
  @State private var values: [String: JSONValue] = [:]
  @State private var problem: String?
  @State private var started = false
  @Environment(\.openURL) private var openURL

  private var open: Bool { card.isOpen }
  private var sending: Bool { store.answering.contains(card.id) }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(card.title).font(.headline)
        if let t = card.text, !t.isEmpty { Text(Markdown.inline(t)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
      }
      switch card.kind {
      case "choice": choice
      case "checklist": checklist
      case "form": form
      case "confirm": EmptyView()
      default: buttons
      }
      if card.kind != "buttons" { actions }
      if let problem { Label(problem, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red) }
      if let a = card.answer { answered(a) }
    }
    .padding(14)
    .frame(maxWidth: 560, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.04)))
    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    .onAppear(perform: start)
  }

  // MARK: kinds

  @ViewBuilder private var buttons: some View {
    if !open {
      // Answered: the options as they were, the chosen one filled; nothing to press but links.
      FlowRow(spacing: 8) {
        ForEach(card.options) { o in
          let chosen = card.answer?.option == o.id
          HStack(spacing: 5) {
            if chosen { Image(systemName: "checkmark") }
            Text(o.label)
          }
          .font(.callout.weight(chosen ? .semibold : .regular))
          .foregroundStyle(chosen ? Color.white : Color.secondary)
          .padding(.horizontal, 12).padding(.vertical, 5)
          .background(Capsule().fill(chosen ? Color.accentColor : Color.clear))
          .overlay(Capsule().strokeBorder(chosen ? Color.clear : Color.primary.opacity(0.15)))
        }
      }
    } else {
      openButtons
    }
  }

  private var openButtons: some View {
    FlowRow(spacing: 8) {
      ForEach(card.options) { o in
        let chosen = card.answer?.option == o.id
        Button {
          if let u = o.url, let url = URL(string: u) { openURL(url) } else { send(CardReply(action: "option", option: o.id)) }
        } label: {
          HStack(spacing: 5) {
            if chosen { Image(systemName: "checkmark") }
            Text(o.label)
            if o.url != nil { Image(systemName: "arrow.up.right").font(.caption) }
          }
          .padding(.horizontal, 4)
        }
        .modifier(OptionStyle(style: o.style, chosen: chosen, open: open))
        .buttonBorderShape(.capsule)
        .disabled((!open || sending) && o.url == nil)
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
              Text(o.label)
              if let d = o.description { Text(d).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
          }
          .padding(.vertical, 6).padding(.horizontal, 8)
          .background(RoundedRectangle(cornerRadius: 10).fill(option == o.id ? Color.accentColor.opacity(0.1) : .clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!open || sending)
      }
    }
  }

  private var checklist: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("\(checked.count) of \(card.items.count) selected").font(.callout).foregroundStyle(.secondary)
        Spacer()
        if open {
          Button("Select All") { checked = Set(card.items.map(\.id)) }.buttonStyle(.borderless).foregroundStyle(Color.accentColor)
          Button("None") { checked = [] }.buttonStyle(.borderless).foregroundStyle(Color.accentColor)
        }
      }
      ScrollView {
        VStack(spacing: 0) {
          ForEach(card.items) { item in
            Toggle(isOn: Binding(get: { checked.contains(item.id) }, set: { on in
              if on { checked.insert(item.id) } else { checked.remove(item.id) }
              problem = nil
            })) {
              HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                  Text(item.label).lineLimit(2)
                  if let d = item.detail { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 8)
                if let m = item.meta { Text(m).font(.caption).foregroundStyle(.secondary) }
              }
            }
            .toggleStyle(.checkbox)
            .disabled(!open || sending)
            .padding(.vertical, 5)
            if item.id != card.items.last?.id { Divider() }
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: card.items.count > 6 ? 6 * 42 : nil)
    }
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
    .disabled(!open || sending)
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
        .labelsHidden().datePickerStyle(.field)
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

  private func answered(_ a: CardAnswer) -> some View {
    HStack(spacing: 6) {
      Image(systemName: a.action == "cancel" ? "xmark.circle.fill" : "checkmark.circle.fill")
        .foregroundStyle(a.action == "cancel" ? Color.secondary : Color.accentColor)
      Text(a.summary).fontWeight(.medium)
      if a.via == "telegram" { Text("· in Telegram").foregroundStyle(.secondary) }
      if a.at > 0 { Text("· " + Dates.short(a.at / 1000)).foregroundStyle(.secondary) }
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
}

/// Primary options in the accent colour, danger red, the rest glass; once answered the chosen one stays strong, the rest fade.
private struct OptionStyle: ViewModifier {
  let style: String
  let chosen: Bool
  let open: Bool
  func body(content: Content) -> some View {
    if (open && style != "default") || chosen {
      content.buttonStyle(.borderedProminent).tint(style == "danger" ? .red : .accentColor)
    } else {
      // Neutral: the app-wide accent tint would otherwise paint every option like the primary one.
      content.buttonStyle(.bordered).tint(.primary)
    }
  }
}

enum CardDates {
  static func format(_ d: Date, type: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = type == "date" ? "yyyy-MM-dd" : type == "time" ? "HH:mm" : "yyyy-MM-dd'T'HH:mm"
    return f.string(from: d)
  }
  static func parse(_ s: String?, type: String) -> Date? {
    guard let s else { return nil }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = type == "date" ? "yyyy-MM-dd" : type == "time" ? "HH:mm" : "yyyy-MM-dd'T'HH:mm"
    return f.date(from: s)
  }
}

/// Buttons that wrap onto the next line when the row is full (Telegram's inline keyboard).
struct FlowRow: Layout {
  var spacing: CGFloat = 8
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews)
    return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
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
}
