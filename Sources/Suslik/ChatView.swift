import SwiftUI
import UniformTypeIdentifiers
import SuslikKit

/// One chat: messages (bot replies full width, the owner's in bubbles of the system accent colour), the bot's thinking steps while it
/// works, and the composer (text, files by drag & drop / paste / the + button, reply bar).
struct ChatView: View {
  let store: Store
  let chat: Chat
  /// A message to bring into view and briefly highlight (from Favourites, Files or a search).
  var focus: Int64?
  @Binding var inspector: InspectorTarget?
  @State private var highlighted: Int64?
  @State private var draft: String
  @State private var files: [URL]
  @State private var replyTo: Message?
  /// The selected fragment a reply quotes ("Reply with Quote"), nil for the whole message.
  @State private var replyQuote: String?
  /// The message a saved draft replies to, until it is loaded.
  @State private var draftReplyId: Int64?
  /// A comment being written or edited (its quote shown above the field).
  @State private var editing: TextComment?
  @State private var dropTargeted = false
  /// What he had read when the chat opened (nil when nothing was unread), and the reply "New Messages" goes above.
  @State private var unreadAfter: Int64?
  @State private var firstUnread: Int64?
  /// Whether the chat has been scrolled to where it opens (the first unread reply, or the end).
  @State private var placed = false
  /// When it was placed: the first moments' scrolling is the chat settling, not him reaching the top.
  @State private var placedAt = Date.distantFuture
  @State private var atBottom = true
  /// The newest message he has seen at the bottom (the count on the scroll-down button is what came after).
  @State private var seenUpTo: Int64 = 0
  @State private var keepSeen = false
  @State private var scrollRequest: ScrollRequest?
  @State private var find = FindModel()
  @State private var finding = false
  /// The messages picked in Select mode (nil when not selecting).
  @State private var selected: Set<Int64>?
  @State private var selectAnchor: Int64?
  @State private var confirmingDelete: [Int64]?

  init(store: Store, chat: Chat, focus: Int64? = nil, inspector: Binding<InspectorTarget?>) {
    self.store = store; self.chat = chat; self.focus = focus; _inspector = inspector
    let saved = store.drafts[chat.id]
    _draft = State(initialValue: saved?.text ?? "")
    _files = State(initialValue: saved?.files ?? [])
    _replyQuote = State(initialValue: saved?.replyQuote)
    _draftReplyId = State(initialValue: saved?.replyTo)
    _unreadAfter = State(initialValue: chat.unreadCount > 0 ? chat.lastReadId : nil)
  }

  private var timeline: [Message] { store.timeline(chat.id) }

  private var currentDraft: ChatDraft {
    let reply = replyTo?.id ?? draftReplyId
    return ChatDraft(text: draft, files: files, replyTo: reply, replyQuote: reply == nil ? nil : replyQuote)
  }

  var body: some View {
    dialogs(commands(base))
  }

  private var base: some View {
    conversation
    .frame(minWidth: 380)
    // suslik:// links in replies: people and meetings open on the right, chats open in the list.
    .environment(\.openURL, OpenURLAction { url in
      switch SuslikLink(url) {
      case .person(let pid): inspector = .person(pid); return .handled
      case .meeting(let id): inspector = .meeting(id); return .handled
      case .chat(let id): NotificationCenter.default.post(name: .suslikShow, object: "chat:\(id)"); return .handled
      case .skill(let name, let at): inspector = .skill(name, at); return .handled
      case .note, .inbox: NotificationCenter.default.post(name: .suslikShow, object: SuslikLink(url)!.showTarget); return .handled
      case nil:
        // Notes and mail open in their own places (RootView's sections).
        if let target = SourceLink(url: url, title: "")?.showTarget {
          NotificationCenter.default.post(name: .suslikShow, object: target); return .handled
        }
        if let link = DeepLink(url) { DeepLinks.route(link); return .handled }
        return .systemAction
      }
    })
    .navigationTitle(chat.displayTitle)
    .navigationSubtitle(store.isThinking(chat.id) ? "thinking…" : store.typing.contains(chat.id) ? "typing…" : "")
    .task { await store.open(chat.id) }
    // Files shared in from Finder, the Dock or Services: into this composer, waiting for his words.
    .task(id: store.incoming[chat.id]?.files.count ?? -1) {
      guard let shared = store.incoming[chat.id] else { return }
      store.incoming[chat.id] = nil
      files.append(contentsOf: shared.files)
      if !shared.text.isEmpty { draft = draft.isEmpty ? shared.text : draft + "\n" + shared.text }
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikDemoSend)) { n in
      if let t = n.object as? String { draft = t; send() }
    }
    // A widget's result to edit before sending.
    .onReceive(NotificationCenter.default.publisher(for: .suslikDraft)) { n in
      if let d = n.object as? ComposerDraft, d.chatId == chat.id { draft = draft.isEmpty ? d.text : draft + "\n" + d.text }
    }
  }

  /// Find, Select, coming back to the app, and the draft kept as he types.
  private func commands(_ v: some View) -> some View {
    v.onReceive(NotificationCenter.default.publisher(for: .suslikFind)) { n in
      selected = nil
      finding = true
      if let q = n.object as? String { find.query = q }
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikFindStep)) { n in
      if finding, let d = n.object as? Int { step(d) }
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikSelect)) { n in
      closeFind()
      selected = Set(n.object as? [Int64] ?? [])
    }
    // Back in the app: the newest messages again (a reply can have changed while he was away).
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task {
        await store.recheck(chat.id)
        // He is looking at it now: what came while he was away is read (the menu bar and Dock counts drop).
        if let c = store.chat(chat.id), c.unreadCount > 0 || c.markedUnread { await store.setUnread(chat.id, false) }
      }
    }
    .onChange(of: currentDraft) { _, d in store.drafts.set(d, for: chat.id) }
    .onChange(of: store.messages[chat.id]?.count, initial: true) { _, _ in
      if replyTo == nil, let rid = draftReplyId, let m = timeline.first(where: { $0.id == rid }) { replyTo = m; draftReplyId = nil }
    }
    .onDisappear { if store.visibleChatId == chat.id { store.visibleChatId = nil } }
  }

  private func dialogs(_ v: some View) -> some View {
    v.sheet(item: $editing) { c in
      CommentEditor(comment: c) { text in
        var saved = c; saved.text = text
        if store.comments[chat.id]?.contains(where: { $0.id == c.id }) == true { store.updateComment(saved) } else { store.addComment(saved) }
      }
    }
    .confirmationDialog(confirmingDelete?.count == 1 ? "Delete this message?" : "Delete \(confirmingDelete?.count ?? 0) messages?",
                        isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }),
                        presenting: confirmingDelete) { ids in
      Button("Delete", role: .destructive) {
        selected = nil
        Task { await store.deleteMessages(chatId: chat.id, ids: ids) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { ids in
      Text(ids.count == 1 ? "It is deleted from this chat on all your devices." : "They are deleted from this chat on all your devices.")
    }
  }

  private var conversation: some View {
    conversationBody
      // A chat made from others, or about meetings: where it came from, one click away.
      .safeAreaInset(edge: .top, spacing: 0) { ChatContextBar(store: store, chat: chat, inspector: $inspector) }
  }

  private var conversationBody: some View {
    ScrollViewReader { proxy in
      insets(scrolling(messageList(proxy), proxy), proxy)
    }
    .overlay {
      if dropTargeted {
        RoundedRectangle(cornerRadius: 18).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
          .padding(10).allowsHitTesting(false)
      }
    }
    .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
      for p in providers {
        _ = p.loadObject(ofClass: URL.self) { url, _ in
          if let url { Task { @MainActor in files.append(url) } }
        }
      }
      return true
    }
  }

  private func messageList(_ proxy: ScrollViewProxy) -> some View {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          if store.hasOlder[chat.id] == true {
            Group {
              if store.loadingOlder.contains(chat.id) { ProgressView().controlSize(.small) }
              else { Button("Load earlier messages") { Task { await loadOlder(proxy) } }.buttonStyle(.borderless) }
            }
            .frame(maxWidth: .infinity)
          }
          let lastReply = timeline.last(where: { $0.fromBot && $0.id > 0 })?.id
          ForEach(Timeline.entries(timeline, firstUnread: firstUnread)) { e in
            entry(e, lastReply: lastReply).id(e.id)
          }
          if let a = store.activities[chat.id], a.active, a.phase != "answering" {
            ThinkingView(activity: a).id("thinking")
          }
          Color.clear.frame(height: 1).id("bottom")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: 860)
        .frame(maxWidth: .infinity)
      }
      .modifier(ChatTextScaling())
      .defaultScrollAnchor(.bottom, for: .initialOffset)  // opens at the end; growth does not pull the view down
  }

  private func scrolling(_ v: some View, _ proxy: ScrollViewProxy) -> some View {
      v.onScrollGeometryChange(for: ScrollEdges.self) { g in
        ScrollEdges(top: g.visibleRect.minY < 120, bottom: g.visibleRect.maxY >= g.contentSize.height - 60)
      } action: { old, new in
        if new.bottom != atBottom {
          atBottom = new.bottom
          if new.bottom { keepSeen = false } else if !keepSeen { seenUpTo = timeline.last(where: { $0.id > 0 })?.id ?? 0 }
        }
        // At the top: the earlier page comes by itself (the button stays for when it does not).
        if new.top, !old.top, placed, Date().timeIntervalSince(placedAt) > 0.8 { Task { await loadOlder(proxy) } }
      }
      .onChange(of: timeline.last?.text, initial: true) { _, _ in
        if !placed { place(proxy) } else if highlighted == nil, atBottom { proxy.scrollTo("bottom", anchor: .bottom) }
      }
      .onChange(of: scrollRequest) { _, r in
        guard let r else { return }
        withAnimation { if let m = r.message { proxy.scrollTo(m, anchor: r.anchor) } else { proxy.scrollTo("bottom", anchor: .bottom) } }
      }
      .task(id: focus) { if let focus { await jump(to: focus, fade: true) } }
      .task(id: finding ? find.query : nil) {
        guard finding else { return }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        await find.run(chatId: chat.id, held: timeline, backend: store.backend)
        if let c = find.current { await jump(to: c, fade: false) } else { highlighted = nil }
      }
      .onChange(of: store.activities[chat.id]?.steps.count) { _, _ in if atBottom { proxy.scrollTo("bottom", anchor: .bottom) } }
  }

  private func insets(_ v: some View, _ proxy: ScrollViewProxy) -> some View {
      v.safeAreaInset(edge: .top, spacing: 0) {
        if finding {
          FindBar(find: find, step: step, done: closeFind)
        }
      }
      .safeAreaInset(edge: .bottom) {
        VStack(spacing: 6) {
          if let pending = store.comments[chat.id], !pending.isEmpty, selected == nil {
            CommentsTray(comments: pending, edit: { editing = $0 }, remove: { store.removeComment($0) })
              .padding(.horizontal, 20)
              .frame(maxWidth: 900)
          }
          if let selected {
            SelectionBar(count: selected.count, text: Store.copyText(picked(selected)),
                         copy: { copy(picked(selected)) },
                         forward: { NotificationCenter.default.post(name: .suslikForward, object: picked(selected).filter { $0.id > 0 }) },
                         delete: { confirmingDelete = Array(selected) },
                         done: { self.selected = nil })
              .padding(.horizontal, 20).padding(.bottom, 14)
              .frame(maxWidth: 900)
          } else {
            Composer(text: $draft, files: $files, replyTo: $replyTo, readOnly: chat.readOnly, hasComments: !(store.comments[chat.id]?.isEmpty ?? true), send: send,
                     editLast: { store.takeBackLast(chat.id) }, sendVoice: sendVoice)
              .padding(.horizontal, 20).padding(.bottom, 14)
              .frame(maxWidth: 900)
          }
        }
        .overlay(alignment: .topTrailing) {
          if !atBottom && placed {
            ScrollDownButton(count: unseen) { keepSeen = false; scrollRequest = ScrollRequest(message: nil) }
              .padding(.trailing, 28)
              .alignmentGuide(.top) { $0[.bottom] + 10 }
          }
        }
      }
  }

  /// One message with the lines above it (a new day, "New Messages"), and its checkbox in Select mode.
  @ViewBuilder private func entry(_ e: TimelineEntry, lastReply: Int64?) -> some View {
    let m = e.message
    VStack(alignment: .leading, spacing: 14) {
      if let day = e.day { DaySeparator(text: day) }
      if e.unread { UnreadSeparator() }
      HStack(alignment: .center, spacing: 12) {
        if let selected { SelectionMark(on: selected.contains(m.id)) }
        MessageRow(message: m, chat: chat, store: store, isLastReply: m.id == lastReply, onReply: { replyTo = m; replyQuote = nil },
                   onComment: { editing = $0 }, onQuote: { msg, q in replyTo = msg; replyQuote = q },
                   onJump: { id in Task { await jump(to: id, fade: true) } },
                   onSelect: { closeFind(); selected = [m.id]; selectAnchor = m.id },
                   onDelete: { confirmingDelete = [m.id] })
          .equatable()
          .padding(highlighted == m.id ? 6 : 0)
          .background(RoundedRectangle(cornerRadius: 14).fill(Color.accentColor.opacity(highlighted == m.id ? 0.12 : 0)))
          .allowsHitTesting(selected == nil)
      }
      .contentShape(Rectangle())
      .gesture(TapGesture().onEnded { toggle(m) }, including: selected == nil ? .subviews : .all)
    }
  }

  // MARK: reading position

  // feature: chat.reading_position
  /// Where the chat opens: at the first reply he has not read (under "New Messages"), else at the end.
  private func place(_ proxy: ScrollViewProxy) {
    guard store.messages[chat.id] != nil else { return }
    placed = true
    placedAt = Date()
    guard focus == nil else { return }
    if let after = unreadAfter, let first = Timeline.firstUnread(store.messages[chat.id] ?? [], after: after) {
      firstUnread = first
      seenUpTo = after; keepSeen = true
      DispatchQueue.main.async { proxy.scrollTo(first, anchor: .top) }
    } else {
      proxy.scrollTo("bottom", anchor: .bottom)
    }
  }

  private var unseen: Int { timeline.filter { $0.fromBot && !$0.streaming && $0.id > seenUpTo }.count }

  private func loadOlder(_ proxy: ScrollViewProxy) async {
    guard store.hasOlder[chat.id] == true, !store.loadingOlder.contains(chat.id) else { return }
    let top = timeline.first?.id
    await store.loadOlder(chat.id)
    if let top { proxy.scrollTo(top, anchor: .top) }
  }

  /// Brings a message into view and highlights it (briefly, or while Find is on it); earlier pages load as needed.
  private func jump(to id: Int64, fade: Bool) async {
    guard await store.loadUntil(chat.id, messageId: id) else { return }
    highlighted = id
    try? await Task.sleep(nanoseconds: 150_000_000)
    scrollRequest = ScrollRequest(message: id, anchor: .center)
    guard fade else { return }
    try? await Task.sleep(nanoseconds: 2_500_000_000)
    if highlighted == id { withAnimation(.easeOut(duration: 0.6)) { highlighted = nil } }
  }

  // MARK: find

  private func step(_ d: Int) {
    find.step(d)
    if let c = find.current { Task { await jump(to: c, fade: false) } }
  }

  private func closeFind() {
    guard finding else { return }
    finding = false
    find.clear()
    highlighted = nil
  }

  // MARK: selection

  private func picked(_ ids: Set<Int64>) -> [Message] { timeline.filter { ids.contains($0.id) } }

  /// A click picks or unpicks; ⇧-click picks everything from the last one picked.
  private func toggle(_ m: Message) {
    guard var s = selected else { return }
    if NSEvent.modifierFlags.contains(.shift), let a = selectAnchor,
       let i = timeline.firstIndex(where: { $0.id == a }), let j = timeline.firstIndex(where: { $0.id == m.id }) {
      for x in timeline[min(i, j)...max(i, j)] { s.insert(x.id) }
    } else if s.contains(m.id) { s.remove(m.id) } else { s.insert(m.id) }
    selectAnchor = m.id
    selected = s
  }

  private func copy(_ list: [Message]) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(Store.copyText(list), forType: .string)
  }

  /// A recorded voice message goes at once, as its own message (with the reply, if one is set).
  private func sendVoice(_ url: URL) {
    let r = replyTo.map { ReplyTo(messageId: $0.id, quote: replyQuote) }
    store.send(chatId: chat.id, text: "", files: [url], replyTo: r)
    replyTo = nil; replyQuote = nil
  }

  private func send() {
    atBottom = true  // his own message: follow it to the end
    let r = replyTo.map { ReplyTo(messageId: $0.id, quote: replyQuote) }
    store.send(chatId: chat.id, text: draft, files: files, replyTo: r)
    draft = ""; files = []; replyTo = nil; replyQuote = nil; draftReplyId = nil
    keepSeen = false
    scrollRequest = ScrollRequest(message: nil)
  }
}

// feature: chat.message_actions
/// Equatable by what it shows: while the bot streams, only the growing reply is redrawn, not every message above it
/// (its closures made SwiftUI rebuild and re-parse every row on every word: the lag the owner saw, 2026-11-16).
struct MessageRow: View, Equatable {
  nonisolated static func == (a: MessageRow, b: MessageRow) -> Bool {
    // Not the whole chat: its last-message preview changes with every streamed word.
    a.message == b.message && a.isLastReply == b.isLastReply && a.chat.id == b.chat.id && a.chat.displayTitle == b.chat.displayTitle
  }

  let message: Message
  let chat: Chat
  let store: Store
  /// The newest reply keeps its action row in view; the others show it on hover.
  var isLastReply = false
  let onReply: () -> Void
  var onComment: (TextComment) -> Void = { _ in }
  var onQuote: (Message, String) -> Void = { _, _ in }
  /// A reply's header clicked: show the original.
  var onJump: (Int64) -> Void = { _ in }
  var onSelect: (() -> Void)?
  var onDelete: (() -> Void)?
  @State private var hover = false
  @State private var stepsOpen = false
  @Environment(\.messageActions) private var extraActions

  private var voices: [Attachment] { message.attachments.filter { $0.mimeType.hasPrefix("audio/") && !$0.missing } }
  private var others: [Attachment] { message.attachments.filter { !($0.mimeType.hasPrefix("audio/") && !$0.missing) } }

  var body: some View {
    HStack(alignment: .top) {
      if !message.fromBot { Spacer(minLength: 80) }
      VStack(alignment: message.fromBot ? .leading : .trailing, spacing: 6) {
        if message.fromBot, message.id > 0, let run = store.finishedRun(chatId: chat.id, messageId: message.id) {
          ThoughtLine(run: run, open: $stepsOpen)
        }
                if let r = message.replyTo { ReplyHeader(reply: r, chat: chat, store: store) { onJump(r.messageId) } }
        ForEach(voices) { a in VoiceAttachmentView(attachment: a, backend: store.backend, onAccent: !message.fromBot) }
        // The bot's pictures are part of its message document (selectable with the text); other files are tiles.
        let tiles = message.fromBot ? others.filter { !($0.isImage && !$0.missing) } : others
        if !tiles.isEmpty { AttachmentsView(attachments: tiles, store: store) }
        if message.fromBot {
          MessageDocument(text: SkillNotice.linkify(message.text, dateSec: message.date), images: message.attachments.filter { $0.isImage && !$0.missing })
          if message.streaming { StreamingCaret() }
          if let card = message.card, !message.streaming { CardView(card: card, chatId: chat.id, store: store).id(card.id + card.state) }
          if !message.streaming, let w = WidgetInfo(message.widget) { WidgetBlock(info: w, chatId: chat.id, store: store) }
          let sources = message.streaming ? [] : Markdown.sources(message.text)
          if !sources.isEmpty { SourceChips(sources: sources) }
          if !message.streaming, message.id > 0 {
            AnswerRow(message: message, store: store, sources: sources, visible: hover || isLastReply, onReply: onReply,
                      onSelect: onSelect, onDelete: onDelete)
          }
        } else if !message.text.isEmpty {
          SelectableText(text: Markdown.inline(message.text), color: .white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor))
        }
        if !message.fromBot || message.streaming || message.id <= 0 {
          Meta(message: message, store: store)
            .opacity(hover || message.favourite || message.delivery == "failed" || message.delivery == "sending" ? 1 : 0.0)
        }
      }
      .frame(maxWidth: message.fromBot ? .infinity : 620, alignment: message.fromBot ? .leading : .trailing)
      if message.fromBot { Spacer(minLength: 0) }
    }
    .onHover { hover = $0 }
    .onReceive(NotificationCenter.default.publisher(for: .suslikShowSteps)) { n in
      if (n.object as? Int64) == message.id { stepsOpen = true }
    }
    // Selecting text in this message: Comment… and Reply with Quote (SelectableText's menu).
    .environment(\.textActions, message.id > 0 ? TextActions(
      comment: { q in onComment(TextComment(chatId: chat.id, messageId: message.id, quote: q, text: "", messageDate: message.date, fromBot: message.fromBot)) },
      quote: { q in onQuote(message, q) }) : nil)
    .contextMenu {
      Button("Copy") { Pasteboard.copy(message.text) }
      Button("Reply", action: onReply)
      if message.fromBot, message.id > 0, !message.text.isEmpty {
        Button(ReadAloud.shared.phase(of: message) == .idle ? "Read Aloud" : "Stop Reading") {
          if ReadAloud.shared.phase(of: message) == .idle { ReadAloud.shared.start(message, backend: store.backend) } else { ReadAloud.shared.stop() }
        }
      }
      if message.id > 0 {
        Button("Forward…") { NotificationCenter.default.post(name: .suslikForward, object: message) }
        Divider()
        Button(message.favourite ? "Remove from Favourites" : "Add to Favourites") {
          Task { await store.setFavourite(message, !message.favourite) }
        }
        if message.fromBot, store.finishedRun(chatId: chat.id, messageId: message.id) != nil {
          Button("Show Steps") { stepsOpen = true }
        }
        if !extraActions.isEmpty {
          Divider()
          ForEach(extraActions) { a in Button(a.title, role: a.destructive ? .destructive : nil) { a.run(message) } }
        }
      }
      if onSelect != nil || onDelete != nil { Divider() }
      if let onSelect { Button("Select Messages", action: onSelect) }
      if let onDelete { Button("Delete…", role: .destructive, action: onDelete) }
    }
    // ⌘-click starts picking messages, as in Messages.
    .simultaneousGesture(TapGesture().modifiers(.command).onEnded { onSelect?() })
  }
}

// feature: chat.outbox
struct Meta: View {
  let message: Message
  let store: Store
  var body: some View {
    HStack(spacing: 6) {
      if message.favourite { Image(systemName: "star.fill").foregroundStyle(.yellow).help("In Favourites") }
      Text(Date(timeIntervalSince1970: message.date).formatted(date: .omitted, time: .shortened))
      switch message.delivery {
      case "sending": Image(systemName: "clock")
      case "waiting": Label("waiting for the bot", systemImage: "hourglass")
      case "failed":
        Label(message.deliveryError?.error ?? String(localized: "Not sent"), systemImage: "exclamationmark.circle").foregroundStyle(.red)
        if let cid = message.clientId {
          Button("Resend") { store.retry(clientId: cid) }.buttonStyle(.link)
          Button("Delete") { store.discard(clientId: cid) }.buttonStyle(.link).help("Give up on this message")
        }
      case "sent": Image(systemName: "checkmark")
      default: EmptyView()
      }
      if message.fromBot && !message.streaming {
        Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(message.text, forType: .string) } label: {
          Image(systemName: "doc.on.doc")
        }.buttonStyle(.borderless).help("Copy")
      }
    }
    .font(.caption).foregroundStyle(.secondary)
  }
}

// feature: chat.reply
struct ReplyHeader: View {
  let reply: ReplyTo
  let chat: Chat
  let store: Store
  var show: () -> Void = {}
  var body: some View {
    Button(action: show) { header }
      .buttonStyle(.plain)
      .help("Show the original message")
  }

  private var header: some View {
    let target = store.messages[chat.id]?.first { $0.id == reply.messageId }
    return HStack(spacing: 6) {
      Rectangle().fill(Color.accentColor).frame(width: 3)
      VStack(alignment: .leading, spacing: 1) {
        Text(target?.fromBot == false ? "You" : "Суслик").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
        Text(reply.quote ?? Markdown.preview(target?.text ?? "…", limit: 90)).font(.caption).lineLimit(2).foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4).padding(.trailing, 8)
    .fixedSize(horizontal: false, vertical: true)
    .contentShape(Rectangle())
  }
}

struct StreamingCaret: View {
  @State private var on = false
  var body: some View {
    RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(width: 8, height: 14)
      .opacity(on ? 1 : 0.2)
      .onAppear { withAnimation(.easeInOut(duration: 0.5).repeatForever()) { on = true } }
  }
}

// feature: chat.thinking
/// "Thinking…" with the bot's current steps (memory, notes, browsing), as in the Android app.
struct ThinkingView: View {
  let activity: Activity
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button { withAnimation(.snappy) { expanded.toggle() } } label: {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(activity.steps.last(where: { $0.status == "running" })?.label ?? String(localized: "Thinking…")).lineLimit(1)
          Spacer()
          Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
        }
      }
      .buttonStyle(.plain)
      if expanded {
        ForEach(activity.steps) { s in
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: s.status == "done" ? "checkmark.circle.fill" : s.status == "failed" ? "xmark.circle" : "circle.dotted")
              .foregroundStyle(s.status == "done" ? Color.accentColor : .secondary)
            VStack(alignment: .leading) {
              Text(s.label)
              if let sum = s.summary { Text(sum).font(.caption).foregroundStyle(.secondary) }
            }
          }
          .font(.callout)
        }
      }
    }
    .padding(12)
    .frame(maxWidth: 520, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 16))
  }
}

struct Composer: View {
  @Binding var text: String
  @Binding var files: [URL]
  @Binding var replyTo: Message?
  let readOnly: Bool
  var hasComments = false
  let send: () -> Void
  /// ↑ in the empty composer: the last message back for correcting.
  let editLast: () -> (text: String, takenBack: Bool)?
  /// A recorded voice message, to send at once.
  var sendVoice: (URL) -> Void = { _ in }
  @FocusState private var focused: Bool
  @State private var editing: Bool?
  @State private var paste = PasteMonitor()
  private var recorder: VoiceRecorder { .shared }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let r = replyTo {
        HStack {
          Image(systemName: "arrowshape.turn.up.left").foregroundStyle(Color.accentColor)
          Text(Markdown.preview(r.text, limit: 80)).lineLimit(1).foregroundStyle(.secondary)
          Spacer()
          Button { replyTo = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
        }.font(.callout)
      }
      if let editing {
        Label(editing ? "Editing your unsent message" : "Your last message, to correct: it goes as a new message",
              systemImage: "pencil")
          .font(.caption).foregroundStyle(.secondary)
      }
      if let e = recorder.error {
        Label(e, systemImage: "mic.slash").font(.caption).foregroundStyle(.secondary)
      }
      if files.count > PendingSend.maxFiles {
        Label("A message holds up to \(PendingSend.maxFiles) files: the other \(files.count - PendingSend.maxFiles) wait under it, to send with Resend",
              systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.secondary)
      }
      if !files.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(files, id: \.self) { f in
              HStack(spacing: 4) {
                Image(systemName: "doc")
                Text(f.lastPathComponent).lineLimit(1)
                Button { files.removeAll { $0 == f } } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
              }
              .font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
              .glassEffect(.regular, in: .capsule)
            }
          }
        }
      }
      HStack(alignment: .bottom, spacing: 10) {
        Button(action: pickFiles) { Image(systemName: "plus").font(.title3) }
          .buttonStyle(.borderless).help("Attach files")
          .disabled(readOnly)
        if recorder.state != .idle {
          RecordingBar(send: sendVoice)
        } else {
        TextField(readOnly ? "This chat is read-only" : "Message", text: $text, axis: .vertical)
          .textFieldStyle(.plain)
          .lineLimit(1...10)
          .focused($focused)
          .disabled(readOnly)
          .onSubmit(sendIfReady)
          // feature: chat.newline_key
          // Shift-Return: a new line where the cursor is (as in Slack and Telegram); Return sends, ⌥-Return also breaks.
          .onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.contains(.shift) else { return .ignored }
            NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
            return .handled
          }
          .onKeyPress(.upArrow) {
            guard text.isEmpty, files.isEmpty, let last = editLast() else { return .ignored }
            text = last.text; editing = last.takenBack
            return .handled
          }
          .onChange(of: text) { _, t in if t.isEmpty { editing = nil } }
          .onPasteCommand(of: [.fileURL]) { providers in
            for p in providers { _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { Task { @MainActor in files.append(u) } } } }
          }
        }
        if !readOnly && (text.isEmpty && files.isEmpty && !hasComments || recorder.state != .idle) {
          MicButton(disabled: readOnly, send: sendVoice)
        } else {
        Button(action: sendIfReady) {
          Image(systemName: "arrow.up").font(.body.weight(.bold)).foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(Circle().fill(canSend ? Color.accentColor : Color.gray.opacity(0.4)))
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .keyboardShortcut(.return, modifiers: .command)
        }
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .glassEffect(.regular, in: .rect(cornerRadius: 22))
    .onAppear { focused = true }
    // ⌘V of a screenshot or copied picture: attached as a PNG (text pastes as text).
    .onAppear { paste.start { urls in files.append(contentsOf: urls) } }
    .onDisappear { paste.stop() }
    .onChange(of: focused) { _, f in paste.active = f }
  }

  private var canSend: Bool { !readOnly && (hasComments || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty) }

  private func sendIfReady() { if canSend { send() } }

  // feature: chat.attach
  private func pickFiles() {
    let p = NSOpenPanel()
    p.allowsMultipleSelection = true
    p.canChooseDirectories = false
    if p.runModal() == .OK { files.append(contentsOf: p.urls) }
  }
}

/// Writing a comment on a selected fragment: the fragment, then the comment (Return saves, Esc cancels).
struct CommentEditor: View {
  let comment: TextComment
  let save: (String) -> Void
  @State private var text: String
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool

  init(comment: TextComment, save: @escaping (String) -> Void) {
    self.comment = comment; self.save = save
    _text = State(initialValue: comment.text)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(comment.text.isEmpty ? "Comment" : "Edit Comment").font(.headline)
      HStack(alignment: .top, spacing: 8) {
        Rectangle().fill(Color.accentColor).frame(width: 3)
        Text(comment.quote).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
      }
      .fixedSize(horizontal: false, vertical: true)
      TextField("Your comment", text: $text, axis: .vertical)
        .lineLimit(3...8)
        .textFieldStyle(.roundedBorder)
        .focused($focused)
      Text("Sent with your next message, together with any other comments in this chat.")
        .font(.caption).foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(comment.text.isEmpty ? "Add Comment" : "Save") { save(text.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(20)
    .frame(width: 440)
    .onAppear { focused = true }
  }
}

// feature: chat.comments.selection
/// The comments waiting to go with the next message: a count, then each fragment and comment (click to edit, × removes).
struct CommentsTray: View {
  let comments: [TextComment]
  let edit: (TextComment) -> Void
  let remove: (TextComment) -> Void
  @State private var open = true

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button { withAnimation(.snappy) { open.toggle() } } label: {
        HStack(spacing: 6) {
          Image(systemName: "text.bubble")
          Text("\(comments.count) comments").fontWeight(.semibold)
          Text("· sent with your next message").foregroundStyle(.secondary)
          Spacer()
          Image(systemName: open ? "chevron.down" : "chevron.up").foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if open {
        ForEach(Array(comments.enumerated()), id: \.element.id) { i, c in
          HStack(alignment: .top, spacing: 8) {
            Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
              Text("«\(c.quote.replacingOccurrences(of: "\n", with: " "))»").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
              Text(c.text).lineLimit(2)
            }
            Spacer(minLength: 4)
            Button { remove(c) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
              .buttonStyle(.borderless).help("Remove this comment")
          }
          .contentShape(Rectangle())
          .onTapGesture { edit(c) }
        }
      }
    }
    .font(.callout)
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}
