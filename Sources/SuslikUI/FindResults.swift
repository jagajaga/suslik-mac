import SwiftUI
import SuslikKit

// MARK: the results, shared

/// The search's results: one list for both places that show them, the ⌘K palette and the middle column under the
/// toolbar's field (`compact`). Headers, rows, "Show all", recent searches, nothing found; what a click on a result does
/// is the caller's (the palette opens it, the column shows it in the detail column). Never build another: a guard test
/// (FindResultsGuardTests) fails on a second result row.
public struct FindResultsList: View {
  @Bindable var model: SearchPaletteModel
  let store: Store
  /// The middle column: narrower rows (title and date on one line, the rest under it), no ⌘1–9.
  var compact = false
  /// A click on a result row.
  let click: (FindRow) -> Void
  /// Open a result (a double click; the moment line under a meeting opens it at the moment).
  let open: (FindItem, _ moment: Bool) -> Void

  public init(model: SearchPaletteModel, store: Store, compact: Bool = false, click: @escaping (FindRow) -> Void,
              open: @escaping (FindItem, _ moment: Bool) -> Void) {
    self.model = model; self.store = store; self.compact = compact; self.click = click; self.open = open
  }

  public var body: some View {
    let rows = model.rows
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if model.trimmed.isEmpty, !rows.isEmpty { emptyHeaders(rows) } else { list(rows) }
          if compact, model.loading, !rows.isEmpty {
            HStack(spacing: 6) {
              ProgressView().controlSize(.small)
              Text("Searching…").font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
          }
        }
        .padding(.vertical, 6)
      }
      .onChange(of: model.selected) { _, id in
        if let id { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) } }
      }
      .overlay { overlay(rows) }
    }
    .frame(maxHeight: .infinity)
  }

  private func row(_ row: FindRow, _ item: FindItem, big: Bool) -> some View {
    ResultRow(item: item, hint: model.results?.hint(for: item), selected: model.selected == row.id, big: big, compact: compact,
              avatar: avatar(item), click: { click(row) }, open: compact ? { open(item, false) } : {}, openMoment: { open(item, true) })
  }

  /// A chat's own picture beside its chat and its messages (what the chat list shows for it).
  private func avatar(_ item: FindItem) -> Chat? {
    guard item.type == "chat" || item.type == "message", let id = item.chatId else { return nil }
    return store.chat(id)
  }

  @ViewBuilder private func list(_ rows: [FindRow]) -> some View {
    // ⌘1–9 go to the groups in the order shown.
    let numbers: [String: Int] = Dictionary(uniqueKeysWithValues: rows.compactMap { r -> String? in
      if case .header(let g) = r { g.type } else { nil }
    }.enumerated().map { ($0.element, $0.offset + 1) })
    ForEach(rows) { r in
      switch r {
      case .header(let g):
        let n = numbers[g.type] ?? 99
        GroupHeader(title: GroupLook.title(g.type, fallback: g.title), count: g.total, shortcut: !compact && n <= 9 ? n : nil, compact: compact)
          .id(r.id)
      case .topHit(let item):
        VStack(alignment: .leading, spacing: 0) {
          GroupHeader(title: String(localized: "Top Hit"), count: nil, shortcut: nil, compact: compact)
          row(r, item, big: true)
        }
        .id(r.id)
      case .item(_, let item):
        row(r, item, big: false).id(r.id)
      case .more(let g):
        let shown = model.groups.first { $0.type == g.type }?.items.count ?? g.items.count
        MoreRow(title: shown <= 5 ? String(localized: "Show all \(g.total)") : String(localized: "Show more (\(max(0, g.total - shown)) left)"),
                loading: model.paging.contains(g.type), selected: model.selected == r.id, compact: compact) {
          Task { await model.loadMore(g.type) }
        }
        .id(r.id)
      default: EmptyView()
      }
    }
  }

  @ViewBuilder private func emptyHeaders(_ rows: [FindRow]) -> some View {
    let queries = rows.filter { if case .recentQuery = $0 { true } else { false } }
    let items = rows.filter { if case .recentItem = $0 { true } else { false } }
    if !queries.isEmpty {
      GroupHeader(title: String(localized: "Recent Searches"), count: nil, shortcut: nil, compact: compact)
      ForEach(queries) { r in
        if case .recentQuery(let q) = r {
          RecentQueryRow(text: q, selected: model.selected == r.id) { model.query = q }.id(r.id)
        }
      }
    }
    if !items.isEmpty {
      HStack {
        GroupHeader(title: String(localized: "Recently Opened"), count: nil, shortcut: nil, compact: compact)
        Spacer()
        Button("Clear") { model.clearHistory() }.linkLike().font(.caption).padding(.trailing, 18).padding(.top, 8)
      }
      ForEach(items) { r in
        if case .recentItem(let item) = r { row(r, item, big: false).id(r.id) }
      }
    }
  }

  @ViewBuilder private func overlay(_ rows: [FindRow]) -> some View {
    if model.nothingFound {
      ContentUnavailableView.search(text: model.trimmed)
    } else if let e = model.error, rows.isEmpty {
      ContentUnavailableView("Search is not available", systemImage: "exclamationmark.magnifyingglass", description: Text(e))
    } else if compact, rows.isEmpty, model.loading {
      ProgressView()
    } else if !compact, model.trimmed.isEmpty, rows.isEmpty {
      VStack(spacing: 8) {
        Image(systemName: "sparkle.magnifyingglass").font(.system(size: 34)).foregroundStyle(.tertiary)
        Text("People, chats, meetings, files, notes and more").foregroundStyle(.secondary)
        Text("Try from:marcus, in:\"Folder 2\", type:meeting, has:file, \"exact words\" or -word")
          .font(.callout).foregroundStyle(.tertiary).multilineTextAlignment(.center)
      }
      .padding(40)
    }
  }
}

/// The filters the server read out of the query (from:, in:, type:, has:file, after:, before:), each with an × that
/// takes it out of the query.
public struct FindChipsBar: View {
  @Bindable var model: SearchPaletteModel
  var compact = false

  public init(model: SearchPaletteModel, compact: Bool = false) { self.model = model; self.compact = compact }

  public var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(model.chips) { c in
          RemovableChip(icon: ChipLook.icon(c.kind), label: ChipLook.label(c), compact: compact) { model.remove(c) }
        }
      }
      .padding(.horizontal, compact ? 12 : 18)
    }
  }
}

/// A filter shown as a chip with an × that takes it away: the one look for filter chips (the search's, Files').
public struct RemovableChip: View {
  let icon: String
  let label: String
  var compact = false
  let remove: () -> Void

  public init(icon: String, label: String, compact: Bool = false, remove: @escaping () -> Void) {
    self.icon = icon; self.label = label; self.compact = compact; self.remove = remove
  }

  public var body: some View {
    HStack(spacing: 4) {
      Image(systemName: icon).font(.caption)
      Text(label).font(compact ? .caption : .callout).lineLimit(1)
      Button(action: remove) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
        .buttonStyle(.plain)
        .help("Remove this filter")
        .accessibilityLabel(Text("Remove \(label)"))
    }
    .padding(.horizontal, compact ? 8 : 9).padding(.vertical, compact ? 3 : 4)
    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
    .foregroundStyle(Color.accentColor)
  }
}

private struct GroupHeader: View {
  let title: String
  let count: Int?
  let shortcut: Int?
  var compact = false
  var body: some View {
    HStack(spacing: 6) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
      if let count, count > 0 { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
      Spacer()
      if let shortcut { Text("⌘\(shortcut)").font(.caption2.monospaced()).foregroundStyle(.tertiary) }
    }
    .padding(.horizontal, compact ? 14 : 18).padding(.top, 10).padding(.bottom, 3)
  }
}

/// The selection's look: the accent colour, as in Spotlight's list.
private struct RowBackground: View {
  let selected: Bool
  /// Under the pointer: a lighter mark, so the row ⏎ opens stays the clear one.
  var hovering = false
  var compact = false
  var body: some View {
    RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous)
      .fill(selected ? Color.accentColor.opacity(0.22) : hovering ? Color.primary.opacity(0.06) : .clear)
      .padding(.horizontal, compact ? 6 : 8)
  }
}

// The one result row (the palette's and the middle column's): FindResultsGuardTests fails on another.
struct ResultRow: View {
  let item: FindItem
  let hint: (why: String, from: String, to: String)?
  let selected: Bool
  let big: Bool
  /// The middle column: title and date on the first line, who or where on the second, then the words that matched.
  var compact = false
  /// The chat a chat or message result is from: its picture instead of the group's symbol.
  var avatar: Chat? = nil
  let click: () -> Void
  /// A double click.
  var open: () -> Void = {}
  let openMoment: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(alignment: .top, spacing: compact ? 10 : 12) {
      ResultIcon(item: item, size: big ? 40 : 28, chat: avatar).findProbe(item.ref, "icon")
      VStack(alignment: .leading, spacing: 2) {
        if compact { compactHead } else { head }
        if !item.snippet.isEmpty {
          Text(Highlight.text(item.snippet, item.highlights, base: .secondary))
            .font(compact ? .subheadline : .callout)
            .lineLimit(big ? 3 : 2)
            .fixedSize(horizontal: false, vertical: true)
            .findProbe(item.ref, "snippet")
        }
        if let m = item.moment {
          Button(action: openMoment) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
              Image(systemName: "play.circle").foregroundStyle(Color.accentColor)
              Text("at \(FindText.clock(m.t))").monospacedDigit().foregroundStyle(Color.accentColor).fixedSize()
              Text(Highlight.text(m.snippet, m.highlights, base: .secondary)).lineLimit(compact ? 2 : 1)
            }
            .font(.caption)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("Open the meeting at \(FindText.clock(m.t))")
          .findProbe(item.ref, "moment")
        }
      }
    }
    .padding(.horizontal, compact ? 14 : 18).padding(.vertical, big ? 9 : 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RowBackground(selected: selected, hovering: hovering, compact: compact))
    .findProbe(item.ref, "row")
    .contentShape(Rectangle())
    // One click acts at once (the column shows the row; waiting to see whether a second comes made it feel slow), two open.
    .onTapGesture(perform: click)
    .simultaneousGesture(TapGesture(count: 2).onEnded { open() })
    .onHover { hovering = $0 }
  }

  /// The palette's first line: title, who or where, the hint and when, side by side.
  private var head: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(Highlight.text(item.title, item.titleHighlights, base: .primary))
        .font(big ? .title3.weight(.semibold) : .body.weight(.medium))
        .lineLimit(1)
      if let s = subtitle { Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
      Spacer(minLength: 6)
      if let hint { WhyHint(hint: hint) }
      if let at = item.at { Text(When.relative(at)).font(.caption).foregroundStyle(.tertiary).lineLimit(1).fixedSize() }
    }
  }

  /// The column's: title and when, then who or where with the hint (a column is too narrow for all four on a line).
  @ViewBuilder private var compactHead: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(Highlight.text(item.title, item.titleHighlights, base: .primary))
        .font(.headline)
        .lineLimit(1)
        .findProbe(item.ref, "title")
      Spacer(minLength: 4)
      if let at = item.at {
        Text(Dates.short(at.timeIntervalSince1970)).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize().findProbe(item.ref, "date")
      }
    }
    if let hint {
      // Who or where, and the hint beside it while both fit whole; else the hint under it.
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          compactSubtitle.fixedSize()
          WhyHint(hint: hint).fixedSize().findProbe(item.ref, "hint")
          Spacer(minLength: 0)
        }
        VStack(alignment: .leading, spacing: 3) {
          compactSubtitle
          WhyHint(hint: hint).findProbe(item.ref, "hint")
        }
      }
    } else {
      compactSubtitle
    }
  }

  @ViewBuilder private var compactSubtitle: some View {
    if let s = subtitle { Text(s).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).findProbe(item.ref, "subtitle") }
  }

  /// What the row says beside its title: who wrote a message, a moment's time, a file's kind, a note's folder.
  private var subtitle: String? {
    if item.isLine, let t = item.t { return FindText.clock(t) }
    if item.type == "message" { return item.subtitle == "You" ? String(localized: "You") : item.subtitle }
    if item.type == "file", let m = item.mime { return FileKindLook.label(m) }
    return item.subtitle
  }
}

struct WhyHint: View {
  let hint: (why: String, from: String, to: String)
  var body: some View {
    let label = WhyLook.label(hint.why)
    Text(hint.from.isEmpty ? label : "\(label): \(hint.from) → \(hint.to)")
      .font(.caption2)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .padding(.horizontal, 6).padding(.vertical, 1)
      .background(Capsule().strokeBorder(Color.secondary.opacity(0.35)))
      .help("Found by a looser match: \(label)")
  }
}

private struct MoreRow: View {
  let title: String
  let loading: Bool
  let selected: Bool
  var compact = false
  let action: () -> Void
  var body: some View {
    HStack(spacing: 8) {
      Text(title).font(.callout.weight(.medium)).foregroundStyle(Color.accentColor).lineLimit(1)
      if loading { ProgressView().controlSize(.mini) }
      Spacer()
    }
    // Under the results' text, past their icons.
    .padding(.leading, compact ? 52 : 58).padding(.trailing, compact ? 14 : 18).padding(.vertical, 6)
    .background(RowBackground(selected: selected, compact: compact))
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
  }
}

private struct RecentQueryRow: View {
  let text: String
  let selected: Bool
  let action: () -> Void
  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).frame(width: 28)
      Text(text).lineLimit(1)
      Spacer()
    }
    .padding(.horizontal, 18).padding(.vertical, 6)
    .background(RowBackground(selected: selected))
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
  }
}

public struct ResultIcon: View {
  let item: FindItem
  let size: CGFloat
  var chat: Chat? = nil

  public init(item: FindItem, size: CGFloat, chat: Chat? = nil) { self.item = item; self.size = size; self.chat = chat }

  public var body: some View {
    if let chat {
      AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: size)
    } else {
      symbol
    }
  }

  private var symbol: some View {
    Group {
      if let e = item.emoji, !e.isEmpty {
        Text(e).font(.system(size: size * 0.6))
      } else {
        Image(systemName: GroupLook.icon(item))
          .font(.system(size: size * 0.48, weight: .medium))
          .foregroundStyle(.white)
      }
    }
    .frame(width: size, height: size)
    .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(GroupLook.color(item.type).gradient.opacity(item.emoji?.isEmpty == false ? 0.18 : 1)))
  }
}

// MARK: layout probe

/// Where the parts of each result row were laid out, by the row's ref (the layout tests: FindColumnLayoutTests). Nil in
/// the app, where it costs nothing.
@MainActor public final class FindLayoutProbe {
  public init() {}
  public var frames: [String: [String: CGRect]] = [:]
}

private struct FindLayoutProbeKey: EnvironmentKey { static let defaultValue: FindLayoutProbe? = nil }

extension EnvironmentValues {
  public var findLayoutProbe: FindLayoutProbe? {
    get { self[FindLayoutProbeKey.self] }
    set { self[FindLayoutProbeKey.self] = newValue }
  }
}

private struct Probed: ViewModifier {
  @Environment(\.findLayoutProbe) private var probe
  let row: String
  let part: String
  func body(content: Content) -> some View {
    if let probe {
      content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe.frames[row, default: [:]][part] = $0 }
    } else {
      content
    }
  }
}

extension View {
  public func findProbe(_ row: String, _ part: String) -> some View { modifier(Probed(row: row, part: part)) }
}

// MARK: words and looks

/// Matches in bold, the rest in the row's colour (Spotlight's way of showing why a row matched).
public enum Highlight {
  public static func text(_ raw: String, _ spans: [Range<Int>], base: Color, strong: Color = .primary) -> AttributedString {
    // One line of text: line breaks become spaces (one UTF-16 unit for one, so the server's offsets still fit).
    let s = String(String.UnicodeScalarView(raw.unicodeScalars.map { $0 == "\n" || $0 == "\r" || $0 == "\t" ? " " : $0 }))
    var a = AttributedString(s)
    a.foregroundColor = base
    for r in FindText.ranges(spans, in: s) {
      guard let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) else { continue }
      a[lo..<hi].inlinePresentationIntent = .stronglyEmphasized
      a[lo..<hi].foregroundColor = strong
    }
    return a
  }
}

public enum GroupLook {
  public static func title(_ type: String, fallback: String) -> String {
    switch type {
    case "person": String(localized: "People")
    case "folder": String(localized: "Folders")
    case "chat": String(localized: "Chats")
    case "meeting": String(localized: "Meetings")
    case "file": String(localized: "Files")
    case "note": String(localized: "Notes")
    case "inbox": String(localized: "Inbox")
    case "message": String(localized: "Messages")
    case "action": String(localized: "Actions")
    default: fallback
    }
  }

  public static func icon(_ item: FindItem) -> String {
    switch item.type {
    case "person": "person.fill"
    case "folder": "folder.fill"
    case "chat": "bubble.left.and.bubble.right.fill"
    case "meeting": item.isLine ? "text.quote" : "waveform"
    case "file": FileKindLook.icon(item.mime ?? "")
    case "note": "note.text"
    case "inbox": "tray.fill"
    case "message": "text.bubble.fill"
    case "action":
      switch item.link {
      case .newChat: "square.and.pencil"
      case .newFolder: "folder.badge.plus"
      case .settings: "gearshape.fill"
      case .meetings: "waveform"
      case .people: "person.2.fill"
      case .notes: "note.text"
      case .files: "paperclip"
      case .inbox: "tray.fill"
      default: "arrow.right.circle.fill"
      }
    default: "magnifyingglass"
    }
  }

  public static func color(_ type: String) -> Color {
    switch type {
    case "person": .orange
    case "folder": .blue
    case "chat": .green
    case "meeting": .purple
    case "file": .gray
    case "note": .yellow
    case "inbox": .red
    case "message": .teal
    case "action": .indigo
    default: .gray
    }
  }
}

public enum FileKindLook {
  public static func icon(_ mime: String) -> String {
    if mime.hasPrefix("image/") { return "photo.fill" }
    if mime.hasPrefix("audio/") { return "waveform" }
    if mime.hasPrefix("video/") { return "film.fill" }
    if mime == "application/pdf" { return "doc.richtext.fill" }
    if mime.contains("csv") || mime.contains("sheet") { return "tablecells.fill" }
    return "doc.fill"
  }

  public static func label(_ mime: String) -> String {
    if mime.hasPrefix("image/") { return String(localized: "Picture") }
    if mime.hasPrefix("audio/") { return String(localized: "Audio") }
    if mime.hasPrefix("video/") { return String(localized: "Video") }
    if mime == "application/pdf" { return "PDF" }
    if mime.contains("csv") { return "CSV" }
    if mime.contains("markdown") { return "Markdown" }
    return String(localized: "Document")
  }
}

enum WhyLook {
  static func label(_ why: String) -> String {
    switch why {
    case "typo": String(localized: "typo")
    case "translit": String(localized: "translit")
    case "layout": String(localized: "keyboard layout")
    case "stem": String(localized: "word form")
    default: why
    }
  }
}

enum ChipLook {
  static func icon(_ kind: String) -> String {
    switch kind {
    case "person": "person"
    case "folder": "folder"
    case "type": "line.3.horizontal.decrease"
    case "has": "paperclip"
    case "after", "before", "date": "calendar"
    default: "tag"
    }
  }

  static func label(_ c: FindChip) -> String {
    switch c.kind {
    case "person": String(localized: "From \(c.value)")
    case "folder": String(localized: "In \(c.value)")
    case "type": c.value.split(separator: ",").map { GroupLook.title(String($0), fallback: String($0)) }.joined(separator: ", ")
    case "has": String(localized: "Has a file")
    case "after": String(localized: "After \(c.value)")
    case "before": String(localized: "Before \(c.value)")
    default: c.value
    }
  }
}
