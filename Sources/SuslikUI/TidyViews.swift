import SwiftUI
import SuslikKit

// feature: chats.folders.tidy
// Tidy up, the same on the Mac and the iPhone: the row above a folder's chats, the sheet with its groups, the bar in a
// chat just made by combining, and the continue hint over a new chat. What they say is the server's (headlines,
// reasons, notes, the questions to confirm and to undo); the words here are the app's own buttons and its offline note.

/// The captures' and UI checks' way to press Tidy up's buttons without a pointer: "combine:<group id>",
/// "confirm:<group id>" (Combine in "Before combining"), "undo:<combine id>" (the sheet), "undo" (the bar in the new
/// chat), "cancel" (whatever question is open).
public extension Notification.Name {
  static let suslikTidyPress = Notification.Name("suslik.tidyPress")
}

/// The folder whose Tidy up sheet is open (`.sheet(item:)`).
public struct TidyFolder: Identifiable, Equatable, Sendable {
  public let id: Int64
  public init(id: Int64) { self.id = id }
}

/// "Tidy up · 2 groups of similar chats" above a folder's chats, on the folder suggestions' banner; shown only while the
/// folder has a group (Store.tidyGroups(in:)).
public struct TidyEntry: View {
  public let groups: [TidyGroup]
  public let open: () -> Void

  public init(groups: [TidyGroup], open: @escaping () -> Void) { self.groups = groups; self.open = open }

  public var body: some View {
    SuggestionBanner(icon: "rectangle.stack", title: String(localized: "Tidy up · \(groups.count) groups of similar chats"),
                     detail: groups.map(\.headline).joined(separator: "\n"), detailLines: 2) {
      Button("Review…", action: open)
        .buttonStyle(.borderedProminent)
    }
    .contrastProbe("tidy entry")
  }
}

/// The folder's groups, each with its chats to tick, Combine and Not These; the combines that can still be undone under
/// them. Combine asks first when a ticked chat needs it ("Before combining"); done, the new chat opens.
public struct TidySheet: View {
  let store: Store
  let folderId: Int64
  let close: () -> Void
  /// Opens a chat (the new one, once combined).
  let open: (Int64) -> Void
  /// Ticked chats per group, once he changed them (else the server's `checked`).
  @State private var ticked: [Int64: Set<Int64>] = [:]
  @State private var combining: Int64?
  @State private var asking: Asking?
  @State private var undoing: TidyCombine?
  @State private var problem: String?
  @State private var height: CGFloat = 0

  /// What "Before combining" lists, and the tokens Combine then sends.
  struct Asking: Identifiable {
    let group: TidyGroup
    let lines: [String]
    let tokens: Set<String>
    var id: Int64 { group.id }
  }

  public init(store: Store, folderId: Int64, close: @escaping () -> Void, open: @escaping (Int64) -> Void) {
    self.store = store; self.folderId = folderId; self.close = close; self.open = open
  }

  private var groups: [TidyGroup] { store.tidyGroups(in: folderId) }
  private var folderName: String { store.folders.first { $0.id == folderId }.map { "\($0.emoji) \($0.title)" } ?? "" }

  public var body: some View {
    SecretsSheet(title: folderName.isEmpty ? String(localized: "Tidy Up") : String(localized: "Tidy Up \(folderName)"), width: 540, close: close) {
      scrolling
    }
    .alert(String(localized: "Before combining"), isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { a in
      Button("Combine") { run(a.group, confirmed: a.tokens) }
      Button("Cancel", role: .cancel) {}
    } message: { a in
      Text(a.lines.joined(separator: "\n\n"))
    }
    .tidyUndo(store, combine: $undoing, done: {}, failed: { problem = $0 })
    .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
      Button("OK", role: .cancel) {}
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikTidyPress)) { n in
      let parts = (n.object as? String ?? "").split(separator: ":").map(String.init)
      if parts == ["cancel"] { asking = nil; undoing = nil; problem = nil; return }
      guard parts.count == 2, let id = Int64(parts[1]) else { return }
      switch parts[0] {
      case "combine": if let g = groups.first(where: { $0.id == id }) { press(g) }
      case "confirm": if let a = asking, a.group.id == id { asking = nil; run(a.group, confirmed: a.tokens) }
      case "undo": undoing = store.tidy.recent.first { $0.id == id }
      default: break
      }
    }
  }

  /// The groups and Recent: on the Mac a scrolling part of the sheet as tall as it needs, up to most of a window; the
  /// iPhone's sheet scrolls by itself.
  @ViewBuilder private var scrolling: some View {
    #if os(macOS)
    // No room kept for the scroller (it overlays): the groups' buttons end where the sheet's Done does.
    ScrollView { content }
      .frame(height: min(max(height, 120), 520))
      .scrollBounceBehavior(.basedOnSize)
    #else
    content
    #endif
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 22) {
      if groups.isEmpty {
        Text("Nothing to tidy here right now.").foregroundStyle(.secondary)
      }
      ForEach(groups) { g in section(g) }
      let recent = store.tidy.recent
      if !recent.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text("Recent").font(.headline)
          ForEach(recent) { c in
            // The words take the row's width (beside a Spacer they were given half of it on the iPhone).
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              Text(c.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
              Button("Undo…") { undoing = c }
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
  }

  private func checked(_ g: TidyGroup) -> Set<Int64> { ticked[g.id] ?? g.initiallyChecked }

  private func section(_ g: TidyGroup) -> some View {
    let on = checked(g)
    return VStack(alignment: .leading, spacing: 4) {
      Text(g.headline).font(.headline).fixedSize(horizontal: false, vertical: true)
      if !g.reason.isEmpty {
        Text(g.reason).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      VStack(spacing: 0) {
        ForEach(g.chats) { c in
          ChoiceRow(isOn: Binding(get: { on.contains(c.id) && c.selectable }, set: { v in
            var s = checked(g)
            if v { s.insert(c.id) } else { s.remove(c.id) }
            ticked[g.id] = s
          }), title: c.title, detail: c.note.isEmpty ? nil : c.note, meta: c.when)
          .disabled(!c.selectable || combining != nil)
          .padding(.vertical, 5)
          if c.id != g.chats.last?.id { Divider() }
        }
      }
      .padding(.top, 6)
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        if combining == g.id { ProgressView().controlSize(.small) }
        Button("Not These") { Task { if let e = await store.dismissTidy(g) { problem = e } } }
          .disabled(combining != nil)
        Button("Combine") { press(g) }
          .buttonStyle(.borderedProminent)
          .disabled(on.filter { id in g.chats.contains { $0.id == id && $0.selectable } }.count < 2 || combining != nil)
      }
      .padding(.top, 6)
    }
  }

  /// Combine: "Before combining" first when a ticked chat asks for it.
  private func press(_ g: TidyGroup) {
    let on = checked(g)
    let asks = g.chats.filter { on.contains($0.id) && $0.selectable && !$0.confirm.isEmpty }
    if asks.isEmpty { run(g, confirmed: []); return }
    asking = Asking(group: g, lines: asks.map { $0.note.isEmpty ? $0.title : "\($0.title): \($0.note)" }, tokens: Set(asks.flatMap(\.confirm)))
  }

  private func run(_ g: TidyGroup, confirmed: Set<String>) {
    combining = g.id
    Task {
      let outcome = await store.combine(g, checked: checked(g), folderId: folderId, confirmed: confirmed)
      combining = nil
      switch outcome {
      case .combined(_, let chat):
        close()
        open(chat.id)
      case .confirm(let list):
        // The server knows of more to agree to (an automation made a minute ago): its words, then again.
        asking = Asking(group: g, lines: list.map(\.text), tokens: confirmed.union(list.map(\.token)))
      case .failed(let words):
        problem = words
      }
    }
  }
}

extension View {
  /// Undo for [combine] (set to ask): the server's question, its two answers (remove the new chat, keep it too) and
  /// Cancel. [done] once the chats are back; [failed] with what to show.
  public func tidyUndo(_ store: Store, combine: Binding<TidyCombine?>, done: @escaping () -> Void, failed: @escaping (String) -> Void) -> some View {
    let c = combine.wrappedValue
    return alert(c.map { $0.undo.question.isEmpty ? String(localized: "Undo combining?") : $0.undo.question } ?? "",
                 isPresented: Binding(get: { combine.wrappedValue != nil }, set: { if !$0 { combine.wrappedValue = nil } }), presenting: c) { c in
      Button(c.undo.removeLabel.isEmpty ? String(localized: "Remove the New Chat") : c.undo.removeLabel, role: .destructive) {
        Task { if let e = await store.undoTidy(c, keepNew: false) { failed(e) } else { done() } }
      }
      Button(c.undo.keepLabel.isEmpty ? String(localized: "Keep It Too") : c.undo.keepLabel) {
        Task { if let e = await store.undoTidy(c, keepNew: true) { failed(e) } else { done() } }
      }
      Button("Cancel", role: .cancel) {}
    } message: { c in
      Text(c.undo.text)
    }
  }
}

/// In the chat a combine just made: "Combined 3 chats into “Golvik trip”" with Undo, until he closes it.
public struct TidyCombinedBar: View {
  let store: Store
  let chatId: Int64
  /// Back to the folder's list, once undone.
  let back: () -> Void
  @State private var undoing: TidyCombine?
  @State private var problem: String?

  public init(store: Store, chatId: Int64, back: @escaping () -> Void) { self.store = store; self.chatId = chatId; self.back = back }

  public var body: some View {
    if let c = store.tidyJustCombined, c.chatId == chatId {
      ChatTopBar {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
        Text(c.text).font(.callout).lineLimit(2)
        Spacer(minLength: 8)
        Button("Undo…") { undoing = c }.controlSize(.small)
        Button { store.forgetJustCombined() } label: { Image(systemName: "xmark") }
          .buttonStyle(.borderless)
          .accessibilityLabel("Close")
      }
      .tidyUndo(store, combine: $undoing, done: back, failed: { problem = $0 })
      .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK", role: .cancel) {} }
      .onReceive(NotificationCenter.default.publisher(for: .suslikTidyPress)) { n in
        if n.object as? String == "undo" { undoing = c }
        if n.object as? String == "cancel" { undoing = nil; problem = nil }
      }
    }
  }
}

// feature: chats.tidy.hint
/// Over a new chat that starts what a recent one covers: the server's "This looks like “Golvik hotel” from 2 days ago.
/// Continue there?" with its two answers. Typing and sending go on as ever under it.
public struct ContinueHintBar: View {
  let store: Store
  let chat: Chat
  /// Opens the earlier chat once his words went there.
  let open: (Int64) -> Void
  @State private var busy = false
  @State private var problem: String?

  public init(store: Store, chat: Chat, open: @escaping (Int64) -> Void) { self.store = store; self.chat = chat; self.open = open }

  public var body: some View {
    if let hint = chat.continueHint {
      ChatTopBar {
        // On one line where it fits; else the words over the buttons.
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 10) {
            words(hint)
            Spacer(minLength: 8)
            buttons(hint)
          }
          VStack(alignment: .leading, spacing: 6) {
            words(hint)
            HStack(spacing: 8) { Spacer(minLength: 0); buttons(hint) }
          }
        }
      }
      .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK", role: .cancel) {} }
    }
  }

  private func words(_ hint: ContinueHint) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: "arrow.turn.up.left").foregroundStyle(.tint)
      Text(hint.text).font(.callout).fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private func buttons(_ hint: ContinueHint) -> some View {
    HStack(spacing: 8) {
      if busy { ProgressView().controlSize(.small) }
      Button(hint.dismissLabel.isEmpty ? String(localized: "Not Now") : hint.dismissLabel) {
        Task { if let e = await store.dismissHint(chatId: chat.id) { problem = e } }
      }
      Button(hint.continueLabel.isEmpty ? String(localized: "Continue There") : hint.continueLabel) {
        busy = true
        Task {
          switch await store.continueHint(chatId: chat.id) {
          case .success(let target): open(target.id)
          case .failure(let f): problem = f.message
          }
          busy = false
        }
      }
      .buttonStyle(.borderedProminent)
    }
    .controlSize(.small)
    .disabled(busy)
    .fixedSize()
  }
}

/// The bars over a chat: Tidy up's (the continue hint and, in a chat just made by combining, its Undo) and Continue in
/// New Chat's (its progress, the old chat's automations, what could not be done; feature: chats.new_thread).
public struct ChatTidyBars: View {
  let store: Store
  let chat: Chat
  let open: (Int64) -> Void
  let back: () -> Void

  public init(store: Store, chat: Chat, open: @escaping (Int64) -> Void, back: @escaping () -> Void) {
    self.store = store; self.chat = chat; self.open = open; self.back = back
  }

  public var body: some View {
    VStack(spacing: 0) {
      ContinueHintBar(store: store, chat: chat, open: open)
      TidyCombinedBar(store: store, chatId: chat.id, back: back)
      NewThreadBars(store: store, chat: chat)
    }
  }
}
