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

  /// Another account, or none: the palette and its search were the last one's.
  func accountChanged() {
    close()
    panel?.contentView = nil
    model = nil
    store = nil
  }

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
    route(link, from: store)
  }

  /// A link the app opens itself: Settings in its window, everything else in the main window.
  /// Held until a main window takes it (ShowRequests), in the account of [store] when it is a result's.
  static func route(_ link: SuslikLink, from store: Store? = nil, requests: ShowRequests = .shared) {
    if case .settings(let page) = link { SettingsRouter.shared.open(page: page); return }
    requests.ask(link.showTarget, from: store)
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
