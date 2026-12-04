import AppKit
import QuickLook
import QuickLookUI
import SwiftUI
import SuslikKit
import SuslikUI

// feature: search.universal
/// ⌘K: one search over everything (people, folders, chats, meetings and moments in them, files, notes, inbox items,
/// messages, the app's own actions), in a floating panel over the main window as Spotlight and Raycast do it.
/// The state is SuslikKit's SearchPaletteModel (unit-tested); this file is the panel, its rows and opening a result.
@MainActor
final class SearchPalette {
  static let shared = SearchPalette()
  /// The panel: a 680-point card with the clear space of its shadow (FloatingCard.space).
  static let size = CGSize(width: 680 + FloatingCard.space.leading + FloatingCard.space.trailing, height: 560)
  private(set) var panel: SearchPanel?
  private var model: SearchPaletteModel?
  private weak var store: Store?

  var isVisible: Bool { panel?.isVisible == true }

  func toggle(store: Store?) {
    if isVisible { TextDiagnostics.shared.noteAndCheck("search palette closed"); close() } else { show(store: store) }
  }

  /// [query]: typed in at once (screenshot runs).
  func show(store: Store?, query: String? = nil) {
    TextDiagnostics.shared.noteAndCheck("search palette shown")
    guard let store else { MainWindow.show(); return }
    let size = Self.size
    if self.store !== store || model == nil {
      model = SearchPaletteModel(backend: store.backend)
      self.store = store
    }
    guard let model else { return }
    if panel == nil {
      let p = SearchPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
      p.isFloatingPanel = true
      p.level = .floating
      p.collectionBehavior = [.fullScreenAuxiliary, .transient, .moveToActiveSpace]
      p.isOpaque = false
      p.backgroundColor = .clear
      p.hasShadow = false  // the glass card draws its own
      p.hidesOnDeactivate = true
      p.isMovableByWindowBackground = true
      panel = p
    }
    guard let p = panel else { return }
    if let query { model.query = query } else { model.query = "" }
    p.keys = { [weak self] k in self?.key(k) ?? false }
    p.contentView = NSHostingView(rootView: SearchPaletteView(model: model, store: store, open: { [weak self] in self?.open($0, moment: $1) },
                                                              close: { [weak self] in self?.close() })
      .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : LaunchOptions.current.appearance == "light" ? .light : nil))
    // Over the main window, a little above its middle (Spotlight sits in the screen's upper third).
    let host = NSApp.windows.first { !($0 is NSPanel) && $0.isVisible && $0.canBecomeMain }?.frame ?? NSScreen.main?.visibleFrame ?? .zero
    p.setFrameOrigin(CGPoint(x: host.midX - size.width / 2, y: host.maxY - size.height - max(40, host.height * 0.08)))
    NSApp.activate()
    p.makeKeyAndOrderFront(nil)
  }

  func close() { panel?.orderOut(nil) }

  /// Screenshot runs: "Show all" on the first group that has more.
  func showAllFirstGroup() {
    guard let model, let g = model.groups.first(where: \.more) else { return }
    Task { await model.loadMore(g.type) }
  }

  /// The palette's keys, before the text field sees them (arrows would move its caret, ⌘1–9 pick folders).
  private func key(_ k: SearchPanel.Key) -> Bool {
    guard let model else { return false }
    switch k {
    case .up: model.move(-1)
    case .down: model.move(1)
    case .group(let n): model.jump(toGroup: n)
    case .escape: if model.query.isEmpty { close() } else { model.query = "" }
    case .enter(let moment):
      guard let a = model.activate() else { return true }
      switch a {
      case .open(let item): open(item, moment: moment && item.moment != nil)
      case .openMoment(let item): open(item, moment: true)
      case .loadMore(let type): Task { await model.loadMore(type) }
      case .search: break
      }
    }
    return true
  }

  /// Opens a result where it lives (as clicking it there would) and tells the server, for ranking.
  func open(_ item: FindItem, moment: Bool) {
    close()
    if let model, let store { SearchPalette.open(item, moment: moment, model: model, store: store) }
  }

  /// A result opened from either list (the palette, the middle column): remembered and told to the server, then shown
  /// where it lives; a file in Quick Look.
  static func open(_ item: FindItem, moment: Bool, model: SearchPaletteModel, store: Store) {
    model.opened(item)
    let link = moment ? item.momentLink : item.link
    if case .file(let id)? = link {
      QuickLookFile.shared.show(fileId: id, name: item.title, backend: store.backend)
      return
    }
    guard let link else { return }
    route(link)
  }

  /// A link the app opens itself: Settings in its window, everything else in the main window.
  static func route(_ link: SuslikLink) {
    if case .settings(let page) = link { SettingsRouter.shared.open(page: page); return }
    let open = MainWindow.isOpen
    MainWindow.show()
    let target = link.showTarget
    // A closed main window opens first: RootView subscribes, then hears it.
    if open { NotificationCenter.default.post(name: .suslikShow, object: target) }
    else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NotificationCenter.default.post(name: .suslikShow, object: target) } }
  }
}

/// The palette's panel: takes the keyboard without being a document window, closes when it loses it.
final class SearchPanel: QuickAskPanel {
  enum Key { case up, down, enter(moment: Bool), escape, group(Int) }
  var keys: ((Key) -> Bool)?

  override func resignKey() {
    super.resignKey()
    // Clicked away, as Spotlight goes; a Quick Look or the result's window taking the keys closes it too.
    orderOut(nil)
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, let keys, let k = key(event), keys(k) { return }
    super.sendEvent(event)
  }

  private func key(_ e: NSEvent) -> Key? {
    let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
    switch Int(e.keyCode) {
    case 126: return .up
    case 125: return .down
    case 36, 76: return mods.contains(.command) ? nil : .enter(moment: mods.contains(.shift))
    case 53: return .escape
    default:
      if mods == .command, let c = e.charactersIgnoringModifiers, let n = Int(c), (1...9).contains(n) { return .group(n) }
      if mods == .control, e.charactersIgnoringModifiers == "n" { return .down }
      if mods == .control, e.charactersIgnoringModifiers == "p" { return .up }
      return nil
    }
  }
}

// MARK: the view

struct SearchPaletteView: View {
  @Bindable var model: SearchPaletteModel
  let store: Store
  let open: (FindItem, Bool) -> Void
  let close: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        field
        if !model.chips.isEmpty { chips }
        Divider()
        results
        Divider()
        footer
      }
      .floatingCard()
      Spacer(minLength: 0)
    }
    .frame(width: SearchPalette.size.width, height: SearchPalette.size.height, alignment: .top)
    .onAppear { focused = true }
  }

  private var field: some View {
    HStack(spacing: 12) {
      Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
      TextField("Search everything", text: $model.query)
        .textFieldStyle(.plain)
        .font(.title2)
        .focused($focused)
      if model.loading {
        ProgressView().controlSize(.small)
      } else if !model.query.isEmpty {
        Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
          .buttonStyle(.plain)
          .help("Clear")
      }
    }
    .padding(.horizontal, 18).padding(.vertical, 14)
  }

  private var chips: some View { FindChipsBar(model: model).padding(.bottom, 10) }

  private var results: some View {
    FindResultsList(model: model, store: store, click: { row in
      if let item = row.item { open(item, false) }
    }, open: open)
  }

  private var footer: some View {
    HStack(spacing: 14) {
      FooterKey(keys: "↑↓", text: String(localized: "Move"))
      FooterKey(keys: "⏎", text: String(localized: "Open"))
      if model.selectedRow?.item?.moment != nil { FooterKey(keys: "⇧⏎", text: String(localized: "Open at the moment")) }
      FooterKey(keys: "⌘1–9", text: String(localized: "Jump to a group"))
      Spacer()
      FooterKey(keys: "esc", text: model.query.isEmpty ? String(localized: "Close") : String(localized: "Clear"))
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 18).padding(.vertical, 9)
  }
}

// MARK: the results, shared

/// The search's results: one list for both places that show them, the ⌘K palette and the middle column under the
/// toolbar's field (`compact`). Headers, rows, "Show all", recent searches, nothing found; what a click on a result does
/// is the caller's (the palette opens it, the column shows it in the detail column). Never build another: a guard test
/// (FindResultsGuardTests) fails on a second result row.
struct FindResultsList: View {
  @Bindable var model: SearchPaletteModel
  let store: Store
  /// The middle column: narrower rows (title and date on one line, the rest under it), no ⌘1–9.
  var compact = false
  /// A click on a result row.
  let click: (FindRow) -> Void
  /// Open a result (a double click; the moment line under a meeting opens it at the moment).
  let open: (FindItem, _ moment: Bool) -> Void

  var body: some View {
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
        Button("Clear") { model.clearHistory() }.buttonStyle(.link).font(.caption).padding(.trailing, 18).padding(.top, 8)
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
struct FindChipsBar: View {
  @Bindable var model: SearchPaletteModel
  var compact = false

  var body: some View {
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
struct RemovableChip: View {
  let icon: String
  let label: String
  var compact = false
  let remove: () -> Void

  var body: some View {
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

private struct FooterKey: View {
  let keys: String
  let text: String
  var body: some View {
    HStack(spacing: 4) {
      Text(keys).font(.caption.monospaced().weight(.medium))
        .padding(.horizontal, 5).padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
      Text(text)
    }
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
      if let at = item.at { Text(at, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.tertiary).lineLimit(1).fixedSize() }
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

struct ResultIcon: View {
  let item: FindItem
  let size: CGFloat
  var chat: Chat? = nil
  var body: some View {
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
@MainActor final class FindLayoutProbe {
  var frames: [String: [String: CGRect]] = [:]
}

private struct FindLayoutProbeKey: EnvironmentKey { static let defaultValue: FindLayoutProbe? = nil }

extension EnvironmentValues {
  var findLayoutProbe: FindLayoutProbe? {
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
  func findProbe(_ row: String, _ part: String) -> some View { modifier(Probed(row: row, part: part)) }
}

// MARK: words and looks

/// Matches in bold, the rest in the row's colour (Spotlight's way of showing why a row matched).
enum Highlight {
  static func text(_ raw: String, _ spans: [Range<Int>], base: Color, strong: Color = .primary) -> AttributedString {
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

enum GroupLook {
  static func title(_ type: String, fallback: String) -> String {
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

  static func icon(_ item: FindItem) -> String {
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

  static func color(_ type: String) -> Color {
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

enum FileKindLook {
  static func icon(_ mime: String) -> String {
    if mime.hasPrefix("image/") { return "photo.fill" }
    if mime.hasPrefix("audio/") { return "waveform" }
    if mime.hasPrefix("video/") { return "film.fill" }
    if mime == "application/pdf" { return "doc.richtext.fill" }
    if mime.contains("csv") || mime.contains("sheet") { return "tablecells.fill" }
    return "doc.fill"
  }

  static func label(_ mime: String) -> String {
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

// MARK: Quick Look

/// A file from a search result (or a suslik://file link), shown in Quick Look.
@MainActor
final class QuickLookFile: NSObject, @preconcurrency QLPreviewPanelDataSource {
  static let shared = QuickLookFile()
  private var url: URL?
  private var requests = QuickLookRequests()
  /// The names of files seen in search results, for links that carry only the id (Quick Look needs the extension).
  var names: [String: String] = [:]

  func show(fileId: String, name: String?, backend: Backend) {
    let name = name ?? names[fileId] ?? "file"
    names[fileId] = name
    let n = requests.begin()
    Task {
      do {
        let u = try await FileCache.shared.url(fileId: fileId, name: name, backend: backend)
        guard requests.isLatest(n) else { return }   // a newer result or link was clicked while this one downloaded
        url = u
        NSApp.activate()
        guard let p = QLPreviewPanel.shared() else { Platform.open(u); return }
        p.dataSource = self
        p.reloadData()
        p.makeKeyAndOrderFront(nil)
      } catch { if requests.isLatest(n) { NSSound.beep() } }
    }
  }

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }
  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { url as NSURL? }
}
