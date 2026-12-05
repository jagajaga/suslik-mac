import SwiftUI
import SuslikKit

// feature: chats.folders.tidy
// Tidy up, the same on the Mac and the iPhone: the row above a folder's chats (and the indicator while combines run),
// the sheet with its groups, the bar in a chat a combine made, and the continue hint over a new chat. What they say is the server's (headlines,
// reasons, notes, the questions to confirm and to undo); the words here are the app's own buttons and its offline note.

/// The captures' and UI checks' way to press Tidy up's buttons without a pointer: "combine:<group id>",
/// "confirm:<group id>" (Combine in "Before combining"), "combine-all", "confirm-all" (Combine in Combine all's "Before
/// combining"), "retry:<group id>", "open:<group id>" (a combined group's new chat), "undo-group:<group id>",
/// "dismiss-job:<group id>" (a failed combine's message closed), "undo:<combine id>" (Recent), "undo" (the bar in the
/// new chat), "cancel" (whatever question is open), "scroll-end" (the sheet's groups scrolled to their end).
public extension Notification.Name {
  static let suslikTidyPress = Notification.Name("suslik.tidyPress")
}

/// The folder whose Tidy up sheet is open (`.sheet(item:)`).
public struct TidyFolder: Identifiable, Equatable, Sendable {
  public let id: Int64
  public init(id: Int64) { self.id = id }
}

/// "Tidy up · 2 groups of similar chats" above a folder's chats, on the folder suggestions' banner; shown while the
/// folder has a group waiting for him, or while combines run ("Combining 2 groups… · 1 done", with a spinner: the small
/// indicator once the sheet is closed, above any list). Store.tidyEntry says when and what.
public struct TidyEntry: View {
  public let entry: TidyEntryState
  public let open: () -> Void

  public init(entry: TidyEntryState, open: @escaping () -> Void) { self.entry = entry; self.open = open }

  public var body: some View {
    let n = entry.waiting.count
    let a = entry.activity
    SuggestionBanner(icon: (a?.failed ?? 0) > 0 && (a?.active ?? 0) == 0 ? "exclamationmark.triangle" : "rectangle.stack",
                     title: n > 0 ? String(localized: "Tidy up · \(n) groups of similar chats") : a?.text ?? "",
                     detail: n > 0 ? ([a?.text].compactMap { $0 } + entry.waiting.map(\.headline)).joined(separator: "\n") : "",
                     detailLines: 2, busy: (a?.active ?? 0) > 0) {
      if n > 0 {
        Button("Review…", action: open).buttonStyle(.borderedProminent)
      } else {
        Button("Show…", action: open).buttonStyle(.bordered)
      }
    }
    .contrastProbe("tidy entry")
  }
}

/// The folder's groups, each with its chats to tick, Combine and Not These, Combine All over them, and the combines that
/// can still be undone under them. Combining runs on the server in the background: the sheet stays usable and can be
/// closed; a group's row says "Combining…", then "Combined into …" with Open and Undo, or why it failed, with Retry.
/// Combine asks first when a ticked chat needs it ("Before combining": one question for all the groups of Combine All).
public struct TidySheet: View {
  let store: Store
  let folderId: Int64
  let close: () -> Void
  /// Opens a chat (a combined group's new one).
  let open: (Int64) -> Void
  /// Ticked chats per group, once he changed them (else the server's `checked`).
  @State private var ticked: [Int64: Set<Int64>] = [:]
  @State private var asking: Asking?
  @State private var undoing: TidyCombine?
  @State private var problem: String?
  @State private var height: CGFloat = 0
  /// Where Recent's header and its first row are in the content (the Mac's fold never cuts between them).
  @State private var recentBand: ClosedRange<CGFloat>?
  private static let space = "tidy-content"
  private static let end = "tidy-end"

  /// What "Before combining" asks, and what Combine there does: one group's combine, Combine All, or a failed
  /// combine tried afresh.
  struct Asking: Identifiable {
    enum Scope: Hashable { case group(Int64), all, retry(Int64) }
    let scope: Scope
    let ask: TidyAsk
    var id: Scope { scope }
  }

  public init(store: Store, folderId: Int64, close: @escaping () -> Void, open: @escaping (Int64) -> Void) {
    self.store = store; self.folderId = folderId; self.close = close; self.open = open
  }

  private var groups: [TidyGroup] { store.tidyGroups(in: folderId) }
  private var waiting: [TidyGroup] { store.tidyWaiting(in: folderId) }
  private var folderName: String { store.folders.first { $0.id == folderId }.map { "\($0.emoji) \($0.title)" } ?? "" }

  public var body: some View {
    // feature: chats.folders.tidy.combine_all
    // Combine All stays in view while the groups scroll: pinned over them (the Mac's scrolling part is under it anyway).
    SecretsSheet(title: folderName.isEmpty ? String(localized: "Tidy Up") : String(localized: "Tidy Up \(folderName)"), width: 540, close: close,
                 pinned: waiting.count >= 2 ? combineAll : nil) {
      scrolling
    }
    .alert(String(localized: "Before combining"), isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { a in
      Button(a.scope == .all ? String(localized: "Combine All") : String(localized: "Combine")) { confirm(a) }
      Button("Cancel", role: .cancel) {}
    } message: { a in
      Text(a.ask.message)
    }
    .tidyUndo(store, combine: $undoing, done: {}, failed: { problem = $0 })
    .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
      Button("OK", role: .cancel) {}
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikTidyPress)) { n in pressed(n.object as? String ?? "") }
  }

  /// "Combine All · 3 groups, 8 chats": every group waiting, as ticked.
  private var combineAll: some View {
    let r = TidyCombineAllRequest.make(waiting, checked: ticked, folderId: folderId, confirmed: [])
    return HStack {
      Spacer(minLength: 0)
      Button(r.label) { pressAll() }
        .buttonStyle(.borderedProminent)
        .disabled(r.groups.isEmpty)
    }
  }

  /// The groups and Recent: on the Mac a scrolling part of the sheet as tall as it needs, up to what keeps the sheet
  /// inside its window, never cut just under Recent's header; the iPhone's sheet scrolls by itself.
  @ViewBuilder private var scrolling: some View {
    #if os(macOS)
    // No room kept for the scroller (it overlays): the groups' buttons end where the sheet's Done does. No soft edge at
    // the fold: it faded a group's buttons out whole, and the sheet looked as if it ended there.
    let shown = TidyFold.height(content: height, limit: TidyFold.limit(window: Platform.sheetParentHeight), keep: recentBand)
    ScrollView { content }
      .frame(height: shown)
      .scrollBounceBehavior(.basedOnSize)
      .scrollIndicatorsFlash(onAppear: true)
      // More below: a hairline where it is cut (the fold can fall between two groups and look like the end).
      .overlay(alignment: .bottom) { if height > shown + 1 { Divider() } }
    #else
    content
    #endif
  }

  private var content: some View {
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: 22) {
        if groups.isEmpty {
          Text("Nothing to tidy here right now.").foregroundStyle(.secondary)
        }
        ForEach(groups) { g in section(g) }
        recentSection
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      // Where the groups end, for scrollTo (an overlay: no room taken).
      .overlay(alignment: .bottom) { Color.clear.frame(height: 1).id(Self.end) }
      .coordinateSpace(.named(Self.space))
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
      // The captures' "scroll-end": the groups scrolled to their end (Combine All still pinned over them).
      .onReceive(NotificationCenter.default.publisher(for: .suslikTidyPress)) { n in
        if n.object as? String == "scroll-end" { withAnimation { proxy.scrollTo(Self.end, anchor: .bottom) } }
      }
    }
  }

  /// The combines made from this folder that can still be undone; nothing at all (no header) when there are none.
  @ViewBuilder private var recentSection: some View {
    let recent = store.tidyRecent(in: folderId)
    if let first = recent.first {
      VStack(alignment: .leading, spacing: 8) {
        // The header and its first row measured together: the Mac's fold moves above them rather than between them.
        VStack(alignment: .leading, spacing: 8) {
          Text("Recent").font(.headline)
          recentRow(first)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { recentBand = $0.minY...$0.maxY }
        .onDisappear { recentBand = nil }
        ForEach(recent.dropFirst()) { c in recentRow(c) }
      }
    }
  }

  private func recentRow(_ c: TidyCombine) -> some View {
    // The words take the row's width (beside a Spacer they were given half of it on the iPhone).
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(c.text).font(.callout).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Undo…") { undoing = c }
    }
  }

  private func checked(_ g: TidyGroup) -> Set<Int64> { ticked[g.id] ?? g.initiallyChecked }

  @ViewBuilder private func section(_ g: TidyGroup) -> some View {
    let starting = store.tidyStarting.contains(g.id)
    VStack(alignment: .leading, spacing: 4) {
      Text(g.headline).font(.headline).fixedSize(horizontal: false, vertical: true)
      // feature: chats.folders.tidy.background
      if let job = g.job, job.state == .done, !starting {
        done(job)
      } else {
        if !g.reason.isEmpty {
          Text(PlainText.flow(g.reason)).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if starting || g.job?.isActive == true {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(g.job?.isActive == true ? g.job?.text ?? "" : String(localized: "Combining…")).font(.callout).foregroundStyle(.secondary)
          }
          .padding(.top, 6)
        } else {
          if let job = g.job, job.state == .failed { failure(job) }
          choices(g)
        }
      }
    }
  }

  /// The group's chats to tick, Not These and Combine.
  @ViewBuilder private func choices(_ g: TidyGroup) -> some View {
    let on = checked(g)
    VStack(spacing: 0) {
      ForEach(g.chats) { c in
        ChoiceRow(isOn: Binding(get: { on.contains(c.id) && c.selectable }, set: { v in
          var s = checked(g)
          if v { s.insert(c.id) } else { s.remove(c.id) }
          ticked[g.id] = s
        }), title: c.title, detail: c.note.isEmpty ? nil : c.note, meta: c.when)
        .disabled(!c.selectable)
        .padding(.vertical, 5)
        if c.id != g.chats.last?.id { Divider() }
      }
    }
    .padding(.top, 6)
    HStack(spacing: 8) {
      Spacer(minLength: 0)
      Button("Not These") { Task { if let e = await store.dismissTidy(g) { problem = e } } }
      Button("Combine") { press(g) }
        .buttonStyle(.borderedProminent)
        .disabled(g.picked(on).count < 2)
    }
    .padding(.top, 6)
  }

  /// "Combined into “Golvik trip”" with Open (the new chat) and Undo; on one line where it fits.
  private func done(_ job: TidyJob) -> some View {
    let words = HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
      Text(job.text).font(.callout).fixedSize(horizontal: false, vertical: true)
    }
    let buttons = HStack(spacing: 8) {
      if job.chatId > 0 { Button("Open") { openChat(of: job) } }
      if let c = job.combine { Button("Undo…") { undoing = c } }
    }
    .fixedSize()
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 10) { words; Spacer(minLength: 8); buttons }
      VStack(alignment: .leading, spacing: 6) { words; HStack { Spacer(minLength: 0); buttons } }
    }
    .padding(.top, 4)
  }

  /// Why a combine failed (nothing was lost), Retry, and a way to close the message.
  private func failure(_ job: TidyJob) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      VStack(alignment: .leading, spacing: 6) {
        Text(job.text).font(.callout).fixedSize(horizontal: false, vertical: true)
        Button(job.retryLabel.isEmpty ? String(localized: "Retry") : job.retryLabel) { retry(job) }
          .controlSize(.small)
      }
      Spacer(minLength: 4)
      Button { Task { if let e = await store.dismissTidyJob(job) { problem = e } } } label: { Image(systemName: "xmark") }
        .buttonStyle(.borderless)
        .accessibilityLabel("Close")
    }
    .padding(.top, 6)
  }

  private func openChat(of job: TidyJob) {
    if let c = job.combine { store.showCombined(c) }
    close()
    open(job.chatId)
  }

  /// Combine: "Before combining" first when a ticked chat asks for it; then it runs in the background.
  private func press(_ g: TidyGroup) {
    if let ask = TidyAsk.before([(g, checked(g))]) { asking = Asking(scope: .group(g.id), ask: ask) } else { run(g, confirmed: []) }
  }

  private func run(_ g: TidyGroup, confirmed: Set<String>) {
    let on = checked(g)
    Task { handle(await store.combine(g, checked: on, folderId: folderId, confirmed: confirmed), scope: .group(g.id)) }
  }

  // feature: chats.folders.tidy.combine_all
  /// Combine All: one "Before combining" for every ticked chat that asks, in every group; then every group in the
  /// background.
  private func pressAll() {
    let w = waiting
    let r = TidyCombineAllRequest.make(w, checked: ticked, folderId: folderId, confirmed: [])
    let picked = w.filter { g in r.groups.contains { $0.id == g.id } }.map { (group: $0, checked: checked($0)) }
    if let ask = TidyAsk.before(picked) { asking = Asking(scope: .all, ask: ask) } else { runAll(confirmed: []) }
  }

  private func runAll(confirmed: Set<String>) {
    let w = waiting, t = ticked
    Task { handle(await store.combineAll(w, checked: t, folderId: folderId, confirmed: confirmed), scope: .all) }
  }

  private func retry(_ job: TidyJob) {
    Task { handle(await store.retryTidy(job, folderId: folderId), scope: .retry(job.groupId)) }
  }

  private func handle(_ outcome: TidyOutcome, scope: Asking.Scope) {
    switch outcome {
    case .started: break
    // The server knows of more to agree to (an automation made a minute ago): its words, then again.
    case .confirm(let ask): asking = Asking(scope: scope, ask: ask)
    case .failed(let words): problem = words
    }
  }

  private func confirm(_ a: Asking) {
    asking = nil
    switch a.scope {
    case .group(let id): if let g = groups.first(where: { $0.id == id }) { run(g, confirmed: a.ask.tokens) }
    case .all: runAll(confirmed: a.ask.tokens)
    case .retry(let id):
      // A Retry the server wants confirmed first: combined afresh, the same chats, with what he agreed to.
      guard let g = groups.first(where: { $0.id == id }) else { return }
      if let job = g.job { ticked[g.id] = Set(job.chatIds) }
      run(g, confirmed: a.ask.tokens)
    }
  }

  private func pressed(_ what: String) {
    let parts = what.split(separator: ":").map(String.init)
    switch parts.first {
    case "cancel": asking = nil; undoing = nil; problem = nil; return
    case "combine-all": pressAll(); return
    case "confirm-all": if let a = asking, a.scope == .all { confirm(a) }; return
    default: break
    }
    guard parts.count == 2, let id = Int64(parts[1]) else { return }
    let g = groups.first { $0.id == id }
    switch parts[0] {
    case "combine": if let g { press(g) }
    case "confirm": if let a = asking, a.scope == .group(id) { confirm(a) }
    case "retry": if let job = g?.job, job.state == .failed { retry(job) }
    case "open": if let job = g?.job, job.state == .done { openChat(of: job) }
    case "undo-group": undoing = g?.job?.combine
    case "dismiss-job": if let job = g?.job { Task { if let e = await store.dismissTidyJob(job) { problem = e } } }
    case "undo": undoing = store.tidy.recent.first { $0.id == id }
    default: break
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
