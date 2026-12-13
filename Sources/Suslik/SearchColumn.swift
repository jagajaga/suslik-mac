import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: search.universal, chats.search
/// The toolbar field's results in the middle column, as Mail and Notes search: live as he types, the chats here whose
/// titles match first (at once), then what the server finds everywhere, grouped. ↓ (or ⏎) from the field goes down into
/// them, ↑ ↓ move, ⏎ opens, esc clears; the detail column shows the row picked (FindPreview). The list, its rows and
/// opening a result are the ⌘K palette's own (FindResultsList, SearchPalette.open): one component for both.
struct FindColumn: View {
  @Bindable var model: SearchPaletteModel
  let store: Store
  /// The toolbar's search field has the keys.
  var fieldFocused: FocusState<Bool>.Binding
  @FocusState private var focused: Bool
  @State private var keys = FindFieldKeys()

  var body: some View {
    VStack(spacing: 0) {
      if !model.chips.isEmpty {
        FindChipsBar(model: model, compact: true).padding(.vertical, 6).findProbe("column", "chips")
        Divider()
      }
      FindResultsList(model: model, store: store, compact: true, click: { row in
        model.pick(row.id)
        focused = true
      }, open: { item, moment in open(item, moment: moment || item.moment != nil) })
    }
    .findProbe("column", "column")
    .focusable()
    .focused($focused)
    .focusEffectDisabled()
    .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape]) { press in
      let k: FindKey = switch press.key { case .upArrow: .up; case .downArrow: .down; case .return: .enter; default: .escape }
      return handle(k) ? .handled : .ignored
    }
    .onAppear { keys.install { handle($0) } }
    .onDisappear { keys.remove() }
  }

  /// One key, from the field (FindFieldKeys) or the results (onKeyPress).
  private func handle(_ k: FindKey) -> Bool {
    switch model.key(k) {
    case .ignored: return false
    case .handled: return true
    case .focusResults: focused = true; return true
    case .focusField: focused = false; fieldFocused.wrappedValue = true; return true
    case .act(let a):
      switch a {
      case .open(let item): open(item, moment: item.moment != nil)
      case .openMoment(let item): open(item, moment: true)
      case .loadMore(let type): Task { await model.loadMore(type) }
      case .search: break
      }
      return true
    }
  }

  private func open(_ item: FindItem, moment: Bool) { FindColumn.open(item, moment: moment, model: model, store: store) }

  /// ⏎ or a double click: the result where it lives (the search is done with), a file in Quick Look (the search stays).
  static func open(_ item: FindItem, moment: Bool, model: SearchPaletteModel, store: Store) {
    if case .file? = item.link {} else { model.query = "" }
    SearchPalette.open(item, moment: moment, model: model, store: store)
  }
}

/// ↓ ⏎ esc typed in the toolbar's search field, before the field sees them (a SwiftUI .searchable field takes no key
/// handlers): only while the results are on screen and the caret is in a search field of the main window.
@MainActor
final class FindFieldKeys {
  private var monitor: Any?

  func install(_ handle: @escaping @MainActor (FindKey) -> Bool) {
    remove()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      let key: FindKey? = switch Int(e.keyCode) {
      case 125: .down
      case 126: .up
      case 36, 76: .enter
      case 53: .escape
      default: nil
      }
      guard let key, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return e }
      let taken = MainActor.assumeIsolated { () -> Bool in
        guard let window = e.window, !(window is NSPanel), let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
              editor.delegate is NSSearchField else { return false }
        return handle(key)
      }
      return taken ? nil : e
    }
  }

  func remove() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

/// The detail column while a search result is picked in the middle column: a chat at the message, a meeting (at the
/// moment), a person, a note, a notification; a file and a folder as a card that opens them.
struct FindPreview: View {
  let item: FindItem
  let store: Store
  @Bindable var model: SearchPaletteModel
  @Binding var inspector: InspectorTarget?
  @Environment(Sections.self) private var sections

  var body: some View {
    switch item.link {
    case .chat(let id, let message)?:
      if let chat = store.chat(id) {
        ChatView(store: store, chat: chat, focus: message ?? item.messageId, inspector: $inspector).id("find-\(id)-\(message ?? 0)")
      } else {
        card
      }
    case .meeting(let id, _)?: RecordingPage(sections: sections, id: id).id("find-\(id)")
    case .person(let id)?: PersonPage(sections: sections, id: id).id("find-\(id)")
    case .note(let path)?: NotePage(sections: sections, path: path).id("find-\(path)")
    case .workspace(let path)?: NotePage(sections: sections, target: .workspace(path)).id("find-workspace-\(path)")
    case .inbox(let id?)?:
      if let n = sections.inbox.first(where: { $0.id == id }) { InboxDetail(sections: sections, item: n).id("find-\(id)") } else { card }
    default: card
    }
  }

  /// A file or a folder (or something the app shows elsewhere): what it is, and the button that opens it (⏎ does too).
  private var card: some View {
    VStack(spacing: 14) {
      ResultIcon(item: item, size: 64)
      Text(item.title).font(.title2.weight(.semibold)).multilineTextAlignment(.center).lineLimit(3)
      if let s = detail { Text(s).foregroundStyle(.secondary).multilineTextAlignment(.center) }
      Button(action: { FindColumn.open(item, moment: false, model: model, store: store) }) { Text(action) }
        .controlSize(.large)
    }
    .padding(40)
    .frame(maxWidth: 420)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var detail: String? {
    var parts: [String] = []
    if let m = item.mime { parts.append(FileKindLook.label(m)) }
    if let n = item.size, n > 0 { parts.append(ByteCountFormatter.string(fromByteCount: n, countStyle: .file)) }
    if let c = item.chatId.flatMap({ store.chat($0) }) { parts.append(String(localized: "in “\(c.displayTitle)”")) }
    if parts.isEmpty, let s = item.subtitle { parts.append(s) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var action: String {
    switch item.link {
    case .file?: String(localized: "Quick Look")
    case .folder?: String(localized: "Open Folder")
    default: String(localized: "Open")
    }
  }
}
