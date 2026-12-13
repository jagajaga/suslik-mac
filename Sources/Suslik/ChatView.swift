import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import SuslikKit
import SuslikUI

/// One chat: messages (bot replies full width, the owner's in bubbles of the system accent colour), the bot's thinking steps while it
/// works, and the composer (text, files by drag & drop / paste / the + button, reply bar).
struct ChatView: View {
  /// The widest the message field gets (inset 20 on each side within 900): what sits over it (NoticeSlot) is no wider.
  static let composerWidth: CGFloat = 860
  let store: Store
  let chat: Chat
  /// A message to bring into view and briefly highlight (from Favourites, Files or a search).
  var focus: Int64?
  @Binding var inspector: InspectorTarget?
  @State private var highlighted: Int64?
  @State private var draft: String
  /// The @-mentions in [draft].
  @State private var draftMentions: [Mention]
  @State private var mentionPicker: MentionPickerModel
  @State private var composerControl = ComposerControl()
  @State private var mentionSpot = MentionSpot()
  /// Bumped when the draft is set from outside the composer (sent, shared text, a widget's words): the field shows it.
  @State private var draftRevision = 0
  @State private var files: [URL]
  @State private var replyTo: Message?
  /// The selected fragment a reply quotes ("Reply with Quote"), nil for the whole message.
  @State private var replyQuote: String?
  /// The message a saved draft replies to, until it is loaded.
  @State private var draftReplyId: Int64?
  /// A comment being written or edited (its quote shown above the field).
  @State private var editing: TextComment?
  @State private var dropTargeted = false
  /// Files dropped or pasted into the composer, being copied into this Mac's own folder (FileIntake).
  @State private var intake = FileIntake()
  /// What he had read when the chat opened (nil when nothing was unread), and the reply "New Messages" goes above.
  @State private var unreadAfter: Int64?
  @State private var firstUnread: Int64?
  /// Whether the chat has been scrolled to where it opens (the first unread reply, or the end).
  @State private var placed = false
  /// When it was placed: the first moments' scrolling is the chat settling, not him reaching the top.
  @State private var placedAt = Date.distantFuture
  @State private var atBottom = true
  /// Opened at an older message (a search hit): read only up to it until he scrolls down to the end (owner: never mark
  /// read what he has not seen). feature: search.universal
  @State private var readingPart = false
  @State private var jumped = false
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
  /// Whether the list was at its top when it last said (the earlier page loads when he reaches it).
  @State private var atTop = false
  /// What the composer and the bars under the list cover (the list scrolls under their glass).
  @State private var bottomInset: CGFloat = 0
  /// A picture of a message double-clicked: Quick Look, with the message's other pictures beside it.
  @State private var preview: URL?
  @State private var previewItems: [URL] = []
  @State private var previewRequests = QuickLookRequests()
  @AppStorage(TextSize.key) private var textScale = 1.0
  /// When the window's "working · N min" was last worked out.
  @State private var subtitleClock = Date()

  /// [preview]: shown beside a suggestion: nothing in it is marked read.
  let previewOnly: Bool

  init(store: Store, chat: Chat, focus: Int64? = nil, inspector: Binding<InspectorTarget?>, previewOnly: Bool = false) {
    self.store = store; self.chat = chat; self.focus = focus; _inspector = inspector; self.previewOnly = previewOnly
    let saved = store.drafts[chat.id]
    _draft = State(initialValue: saved?.text ?? "")
    _draftMentions = State(initialValue: saved?.mentions ?? [])
    _mentionPicker = State(initialValue: MentionPickerModel(backend: store.backend))
    _files = State(initialValue: saved?.files ?? [])
    _replyQuote = State(initialValue: saved?.replyQuote)
    _draftReplyId = State(initialValue: saved?.replyTo)
    _unreadAfter = State(initialValue: chat.unreadCount > 0 ? chat.lastReadId : nil)
    _readingPart = State(initialValue: focus != nil && !previewOnly)
  }

  private var timeline: [Message] { store.timeline(chat.id) }

  private var currentDraft: ChatDraft {
    let reply = replyTo?.id ?? draftReplyId
    return ChatDraft(text: draft, files: files, replyTo: reply, replyQuote: reply == nil ? nil : replyQuote,
                     mentions: MentionText.valid(draftMentions, in: draft))
  }

  var body: some View {
    dialogs(commands(base))
  }

  private var base: some View {
    conversation
    // The @ picker over the list, above the composer: drawn here, not inside the composer's bar (macOS clips a bar's
    // content to the bar, so a picker drawn there was not seen; Looks run 43970014634).
    .mentionPicker(mentionPicker, spot: mentionSpot, control: composerControl)
    .frame(minWidth: 380)
    // suslik:// links in replies: people and meetings open on the right, chats open in the list.
    .environment(\.openURL, OpenURLAction { url in ChatView.open(url) { inspector = $0 } })
    .navigationTitle(chat.displayTitle)
    .navigationSubtitle(ConnectionStatus.text(live: store.live, bot: store.botConnected)
      ?? (store.isThinking(chat.id) ? "thinking…" : store.typing.contains(chat.id) ? "typing…"
          : store.backgroundSubtitle(chat.id, now: subtitleClock.timeIntervalSince1970 * 1000) ?? ""))
    // "working · 6 min" counts on while a background task runs.
    .task(id: store.runningBackground(chat.id).first?.id) {
      while !Task.isCancelled, !store.runningBackground(chat.id).isEmpty {
        subtitleClock = Date()
        try? await Task.sleep(nanoseconds: 15_000_000_000)
      }
    }
    .task { await store.open(chat.id, markRead: !previewOnly, shownUpTo: focus) }
    // Files shared in from Finder, the Dock or Services: into this composer, waiting for his words.
    .task(id: store.incoming[chat.id]?.files.count ?? -1) {
      guard let shared = store.incoming[chat.id] else { return }
      store.incoming[chat.id] = nil
      files.append(contentsOf: shared.files)
      if !shared.text.isEmpty { draft = draft.isEmpty ? shared.text : draft + "\n" + shared.text; draftRevision += 1 }
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikDemoSend)) { n in
      if let t = n.object as? String { draft = t; send() }
    }
    // A widget's result to edit before sending.
    .onReceive(NotificationCenter.default.publisher(for: .suslikDraft)) { n in
      if let d = n.object as? ComposerDraft, d.chatId == chat.id { draft = draft.isEmpty ? d.text : draft + "\n" + d.text; draftRevision += 1 }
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
        if !previewOnly, !readingPart, let c = store.chat(chat.id), c.unreadCount > 0 || c.markedUnread { await store.setUnread(chat.id, false) }
      }
    }
    // feature: chat.drafts
    .onChange(of: currentDraft) { _, d in store.drafts.set(d, for: chat.id) }
    // feature: chats.sync.drafts
    // Another device's draft for this chat (the store took it only because he is not typing here): the composer shows it.
    .onChange(of: store.draftArrivals[chat.id]) { _, _ in takeServerDraft() }
    .onChange(of: store.messages[chat.id]?.count, initial: true) { _, _ in
      if replyTo == nil, let rid = draftReplyId, let m = timeline.first(where: { $0.id == rid }) { replyTo = m; draftReplyId = nil }
    }
    .onDisappear {
      if store.visibleChatId == chat.id { store.visibleChatId = nil }
      // Leaving the chat: its draft goes to the other devices now, not after the typing pause.
      store.composerFocused(chat.id, false)
    }
  }

  private func dialogs(_ v: some View) -> some View {
    v.sheet(item: $editing) { c in
      CommentEditor(comment: c) { text in
        var saved = c; saved.text = text
        if store.comments[chat.id]?.contains(where: { $0.id == c.id }) == true { store.updateComment(saved) } else { store.addComment(saved) }
      }
    }
    // feature: chat.delete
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
      .safeAreaInset(edge: .top, spacing: 0) {
        VStack(spacing: 0) {
          ChatContextBar(store: store, chat: chat, inspector: $inspector)
          // feature: chats.tidy.hint
          // "Continue in …?" over a new chat, and Undo over one a combine just made: the composer stays as it is.
          if !previewOnly, let live = store.chat(chat.id) {
            ChatTidyBars(store: store, chat: live, open: { NotificationCenter.default.post(name: .suslikShow, object: "open:\($0)") },
                         back: { NotificationCenter.default.post(name: .suslikShow, object: "deselect") })
          }
        }
      }
  }

  private var conversationBody: some View {
    insets(scrolling(messageList))
    .overlay {
      if dropTargeted {
        RoundedRectangle(cornerRadius: 18).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
          .padding(10).allowsHitTesting(false)
      }
    }
    .onDrop(of: FileDrop.types, delegate: FileDrop(targeted: $dropTargeted) { takeIn($0) })
    // Pictures put in the composer (pasted, dropped, picked) are decoded while he writes: the bubble Send makes draws
    // them in its first frame.
    .onChange(of: files) { _, now in ChatPictures.prepare(now, chat: chat.id) }
  }

  /// The messages: TGUIKit's TableView (ChatList/), scrolling under the composer's glass.
  private var messageList: some View {
    ChatListView(store: store, config: listConfig, actions: listActions)
      .ignoresSafeArea(.container, edges: .bottom)
      .quickLookPreview($preview, in: previewItems)
  }

  private var listConfig: ChatListConfig {
    var c = ChatListConfig(chat: chat)
    let messages = timeline
    // Finished background tasks go where they finished; running ones are cards at the end (feature: chat.background_work).
    let work = store.backgroundTasks(chat.id)
    c.entries = Timeline.attach(work, to: Timeline.entries(messages, firstUnread: firstUnread))
    c.background = work.filter(\.isRunning)
    c.lastReply = messages.last(where: { $0.fromBot && $0.id > 0 })?.id
    c.hasOlder = store.hasOlder[chat.id] == true
    c.loadingOlder = store.loadingOlder.contains(chat.id)
    c.thinking = store.activities[chat.id]
    c.selected = selected
    c.highlighted = highlighted
    c.scale = CGFloat(textScale)
    c.scrollRequest = scrollRequest
    c.bottomInset = bottomInset
    return c
  }

  private var listActions: ChatListActions {
    ChatListActions(
      reply: { m in replyTo = m; replyQuote = nil },
      comment: { editing = $0 },
      quote: { m, q in replyTo = m; replyQuote = q },
      jump: { id in Task { await jump(to: id, fade: true) } },
      select: { m in closeFind(); selected = [m.id]; selectAnchor = m.id },
      delete: { m in confirmingDelete = [m.id] },
      toggle: { m in toggle(m) },
      openImage: { m, id in openImage(m, id) },
      loadOlder: { Task { await loadOlder() } },
      edges: { e in edgesChanged(e) },
      dropTargeted: { dropTargeted = $0 },
      drop: { takeIn($0) })
  }

  /// He reached the end after opening at an older message: now the whole chat is read, as a normal open reads it.
  private func readToEnd() {
    guard readingPart, jumped else { return }
    readingPart = false
    Task { await store.open(chat.id, markRead: true) }
  }

  /// The list scrolled to (or away from) its top or its end.
  private func edgesChanged(_ new: ScrollEdges) {
    if new.bottom != atBottom {
      atBottom = new.bottom
      if new.bottom { readToEnd() }
      if new.bottom { keepSeen = false } else if !keepSeen { seenUpTo = timeline.last(where: { $0.id > 0 })?.id ?? 0 }
    }
    // At the top: the earlier page comes by itself (the button stays for when it does not).
    if new.top, !atTop, placed, Date().timeIntervalSince(placedAt) > 0.8 { Task { await loadOlder() } }
    atTop = new.top
  }

  private func scrolling(_ v: some View) -> some View {
      v.onChange(of: timeline.last?.text, initial: true) { _, _ in
        if !placed { place() }
      }
      .task(id: focus) { if let focus { await jump(to: focus, fade: true) } }
      .task(id: finding ? find.query : nil) {
        guard finding else { return }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        await find.run(chatId: chat.id, held: timeline, backend: store.backend)
        if let c = find.current { await jump(to: c, fade: false) } else { highlighted = nil }
      }
  }

  private func insets(_ v: some View) -> some View {
      v.safeAreaInset(edge: .top, spacing: 0) {
        if finding {
          FindBar(find: find, step: step, done: closeFind)
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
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
            Composer(text: $draft, mentions: $draftMentions, files: $files, replyTo: $replyTo, readOnly: chat.readOnly,
                     hasComments: !(store.comments[chat.id]?.isEmpty ?? true), chatId: chat.id, picker: mentionPicker,
                     control: composerControl, spot: $mentionSpot, revision: draftRevision,
                     focusChanged: { store.composerFocused(chat.id, $0) }, intake: intake, take: { takeIn($0) },
                     release: { store.releaseComposerFile($0) }, send: send,
                     editLast: { store.takeBackLastWithMentions(chat.id) }, sendVoice: sendVoice)
              .padding(.horizontal, 20).padding(.bottom, 14)
              .frame(maxWidth: Self.composerWidth + 40)
          }
        }
        .padding(.top, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomInset = $0 }
        .hangingAbove(trailing: 28, gap: 10) {
          if !atBottom && placed {
            ScrollDownButton(count: unseen) { keepSeen = false; scrollRequest = ScrollRequest(message: nil) }
          }
        }
      }
  }

  // MARK: reading position

  // feature: chat.reading_position
  /// Where the chat opens: at the first reply he has not read (under "New Messages"), else at the end.
  private func place() {
    guard store.messages[chat.id] != nil else { return }
    placed = true
    placedAt = Date()
    guard focus == nil else { return }
    if let after = unreadAfter, let first = Timeline.firstUnread(store.messages[chat.id] ?? [], after: after) {
      firstUnread = first
      seenUpTo = after; keepSeen = true
      scrollRequest = ScrollRequest(message: first, anchor: .top, animated: false)
    } else {
      scrollRequest = ScrollRequest(message: nil, animated: false)
    }
  }

  private var unseen: Int { timeline.filter { $0.fromBot && !$0.streaming && $0.id > seenUpTo }.count }

  /// The earlier page, above what he reads (the list keeps his place).
  private func loadOlder() async {
    guard store.hasOlder[chat.id] == true, !store.loadingOlder.contains(chat.id) else { return }
    await store.loadOlder(chat.id)
  }

  /// The clicked picture, with the message's other pictures beside it (QuickLookPick: by its own id; a newer click wins).
  private func openImage(_ m: Message, _ fileId: String) {
    let images = m.attachments.filter { $0.isImage && !$0.missing }
    let backend = store.backend
    let n = previewRequests.begin()
    Task {
      let picked = await QuickLookPick.load(images, clicked: fileId, backend: backend)
      guard previewRequests.isLatest(n) else { return }
      guard let picked else { NSSound.beep(); return }
      previewItems = picked.items
      preview = picked.shown
    }
  }

  /// Brings a message into view and highlights it (briefly, or while Find is on it); earlier pages load as needed.
  private func jump(to id: Int64, fade: Bool) async {
    guard await store.loadUntil(chat.id, messageId: id) else { return }
    highlighted = id
    try? await Task.sleep(nanoseconds: 150_000_000)
    scrollRequest = ScrollRequest(message: id, anchor: .center)
    guard fade else { return }
    if id == focus {
      // The whole rest of the chat fits under the message: he sees it all, so it is all read.
      try? await Task.sleep(nanoseconds: 600_000_000)
      jumped = true
      if atBottom { readToEnd() }
    }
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

  /// The draft the store took from another device, into the composer (text, mentions and reply; his files stay).
  private func takeServerDraft() {
    let d = store.drafts[chat.id] ?? ChatDraft()
    draft = d.text
    draftMentions = d.mentions ?? []
    if d.replyTo != (replyTo?.id ?? draftReplyId) {
      replyTo = d.replyTo.flatMap { id in timeline.first { $0.id == id } }
      draftReplyId = replyTo == nil ? d.replyTo : nil
    }
    replyQuote = d.replyTo == nil ? nil : d.replyQuote
    draftRevision += 1
  }

  // feature: chat.attach
  /// Dropped or pasted files into the composer: copied first (FileIntake), the copies listed once they are in.
  private func takeIn(_ items: [IncomingFile]) { intake.take(items) { files.append(contentsOf: $0) } }

  private func send() {
    atBottom = true  // his own message: follow it to the end
    let r = replyTo.map { ReplyTo(messageId: $0.id, quote: replyQuote) }
    store.send(chatId: chat.id, text: draft, files: files, replyTo: r, mentions: draftMentions)
    draft = ""; draftMentions = []; draftRevision += 1; files = []; replyTo = nil; replyQuote = nil; draftReplyId = nil
    keepSeen = false
    scrollRequest = ScrollRequest(message: nil)
  }
}

struct Meta: View {
  let message: Message
  let store: Store
  var body: some View {
    HStack(spacing: 6) {
      if message.favourite { Image(systemName: "star.fill").foregroundStyle(.yellow).help("In Favourites") }
      Text(When.time(Date(timeIntervalSince1970: message.date)))
      switch message.delivery {
      case "sending": Image(systemName: "clock")
      case "waiting": Label("waiting for the bot", systemImage: "hourglass")
      // feature: chat.outbox, chat.outbox.delete_failed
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

// feature: chat.stream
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

  var body: some View {
    ActivityCard(headline: activity.steps.last(where: { $0.status == "running" })?.label ?? String(localized: "Thinking…"),
                 steps: activity.steps)
  }
}

/// The card of work going on, at the end of the chat: a spinner, what it is doing, the steps behind a disclosure.
/// The bot's turn ("Thinking…") and its background tasks are this one card; [title] and [trailing] are a task's.
struct ActivityCard<Trailing: View>: View {
  var title: String? = nil
  let headline: String
  /// Quiet text at the end of the headline's line (a task's model).
  var detail: String? = nil
  let steps: [ActivityStep]
  @ViewBuilder var trailing: Trailing
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Button(action: toggle) {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
              // A task's title may take two lines in a narrow window; what it does now keeps its one.
              if let title { Text(title).fontWeight(.semibold).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
              if let detail {
                // The model goes first when the line is short of room.
                ViewThatFits(in: .horizontal) {
                  HStack(spacing: 8) {
                    Text(headline).lineLimit(1).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                  }
                  Text(headline).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                }
              } else {
                Text(headline).lineLimit(1).foregroundStyle(title == nil ? .primary : .secondary)
              }
            }
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        trailing
        Button(action: toggle) {
          Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expanded ? "Hide the steps" : "Show the steps")
      }
      if expanded {
        ForEach(steps) { s in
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

  private func toggle() { withAnimation(.snappy) { expanded.toggle() } }
}

extension ActivityCard where Trailing == EmptyView {
  init(title: String? = nil, headline: String, detail: String? = nil, steps: [ActivityStep]) {
    self.init(title: title, headline: headline, detail: detail, steps: steps) { EmptyView() }
  }
}

struct Composer: View {
  @Binding var text: String
  @Binding var mentions: [Mention]
  @Binding var files: [URL]
  @Binding var replyTo: Message?
  let readOnly: Bool
  var hasComments = false
  var chatId: Int64?
  let picker: MentionPickerModel
  /// What the field is asked to do from outside (insert a picked mention).
  let control: ComposerControl
  /// Where the composer and its "@" are, for the picker the chat draws over everything (MentionPickerHost).
  @Binding var spot: MentionSpot
  /// Changes when [text] was set from outside the field.
  var revision = 0
  /// The field got (true) or lost the keyboard.
  var focusChanged: (Bool) -> Void = { _ in }
  /// Files on their way into [files] (copied first: FileIntake); Send waits for them.
  var intake: FileIntake?
  /// Files dropped, pasted or picked: to copy into [files] (without one, they go in as they are).
  var take: (([IncomingFile]) -> Void)?
  /// A file he took out of the composer (its copy can go).
  var release: (URL) -> Void = { _ in }
  let send: () -> Void
  /// ↑ in the empty composer: the last message back for correcting.
  let editLast: () -> (text: String, mentions: [Mention], takenBack: Bool)?
  /// A recorded voice message, to send at once.
  var sendVoice: (URL) -> Void = { _ in }
  @State private var editing: Bool?
  @State private var fieldHeight: CGFloat = 16
  @State private var anchor: CGFloat = 0
  /// The field's left edge in the picker's host (the chat), for where the "@" is.
  @State private var fieldX: CGFloat = 0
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
      let coming = intake?.jobs.filter(\.shown) ?? []
      if !files.isEmpty || !coming.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(files, id: \.self) { f in
              HStack(spacing: 6) {
                ComposerThumb(url: f)
                Text(f.lastPathComponent).lineLimit(1)
                Button { files.removeAll { $0 == f }; release(f) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
              }
              .font(.caption).padding(.leading, 4).padding(.trailing, 8).padding(.vertical, 4)
              .glassEffect(.regular, in: .rect(cornerRadius: 12))
            }
            // Dropped files still being copied, after the ones in (where they will be).
            ForEach(coming) { job in IntakeChip(job: job) { intake?.cancel(job.id) } }
          }
        }
        // A chip added at the end (a drop, a copy on its way) is scrolled into view in a narrow window.
        .defaultScrollAnchor(.trailing, for: .sizeChanges)
      }
      HStack(alignment: .bottom, spacing: 10) {
        // The buttons' row is 30 points (mic, send): "+" in the middle of it, and the field's last line too (they sat 8
        // points low beside the mic: every chat capture, Looks run 43967703110).
        Button(action: pickFiles) { Image(systemName: "plus").font(.title3).frame(height: 30) }
          .buttonStyle(.borderless).help("Attach files")
          .disabled(readOnly)
        if recorder.state != .idle {
          RecordingBar(send: sendVoice)
        } else {
          // feature: chat.edit_last
          ComposerField(text: $text, mentions: $mentions, height: $fieldHeight, anchor: $anchor,
                        placeholder: readOnly ? String(localized: "This chat is read-only") : String(localized: "Message"),
                        enabled: !readOnly, chatId: chatId, picker: picker, control: control, revision: revision, submit: sendIfReady,
                        upInEmpty: {
                          guard files.isEmpty, let last = editLast() else { return nil }
                          editing = last.takenBack
                          return (last.text, last.mentions)
                        },
                        focusChanged: focusChanged,
                        attach: { takeIn($0.map(IncomingFile.file)) },
                        drop: { takeIn($0) })
            .frame(height: fieldHeight)
            .padding(.vertical, max(0, (30 - ComposerField.lineHeight) / 2))
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(MentionPickerHost.space)).minX } action: { fieldX = $0; spot.at = $0 + anchor }
            .onChange(of: anchor) { _, a in spot.at = fieldX + a }
            .onChange(of: text) { _, t in if t.isEmpty { editing = nil } }
        }
        if !readOnly && (text.isEmpty && files.isEmpty && !(intake?.busy ?? false) && !hasComments || recorder.state != .idle) {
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
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MentionPickerHost.space)) } action: { spot.composer = $0 }
    .onDisappear { if picker.isOpen { Screenshots.log("mention: composer gone") }; picker.close() }
    // Screenshot runs: typed into the field as if from the keyboard ("⏎" is Return).
    .onReceive(NotificationCenter.default.publisher(for: .suslikDemoType)) { n in if let s = n.object as? String { control.type(s) } }
  }

  private var canSend: Bool {
    Composer.canSend(readOnly: readOnly, copying: intake?.busy ?? false, hasComments: hasComments, text: text, files: files)
  }

  /// Something to send, and nothing dropped still being copied (it would be left behind for the next message).
  static func canSend(readOnly: Bool, copying: Bool, hasComments: Bool, text: String, files: [URL]) -> Bool {
    !readOnly && !copying && (hasComments || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty)
  }

  private func takeIn(_ items: [IncomingFile]) {
    if let take { take(items); return }
    files.append(contentsOf: items.compactMap { if case .file(let u) = $0 { u } else { nil } })
  }

  private func sendIfReady() { if canSend { send() } }

  // feature: chat.attach
  private func pickFiles() {
    let p = NSOpenPanel()
    p.allowsMultipleSelection = true
    p.canChooseDirectories = false
    if p.runModal() == .OK { takeIn(p.urls.map(IncomingFile.file)) }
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

// feature: deeplinks
extension ChatView {
  /// Where a link in a reply goes: a person, a meeting or a skill beside the chat ([inspect]), Settings in its window,
  /// everything else of ours in the main window (a workspace file on its page in Notes: "supplier-calls.csv"), the web
  /// in the browser. An own link is never handed to the system (Platform.open), which would give it back to this app
  /// as one more main window.
  @MainActor static func open(_ url: URL, inspect: (InspectorTarget) -> Void) -> OpenURLAction.Result {
    switch SuslikLink(url) {
    case .person(let pid): inspect(.person(pid)); return .handled
    case .meeting(let id, nil): inspect(.meeting(id)); return .handled
    case .skill(let name, let at): inspect(.skill(name, at)); return .handled
    case .settings(let page): SettingsRouter.shared.open(page: page); return .handled
    case let link?: NotificationCenter.default.post(name: .suslikShow, object: link.showTarget); return .handled
    case nil:
      // Notes and mail open in their own places (RootView's sections).
      if let target = SourceLink(url: url, title: "")?.showTarget {
        NotificationCenter.default.post(name: .suslikShow, object: target); return .handled
      }
      if Platform.isOwnLink(url) { DeepLinks.open(url); return .handled }
      return .systemAction
    }
  }
}

// feature: chat.attach
/// A file in the composer: a picture's own thumbnail (pasted, dropped, picked, shared in), else a document symbol, so he
/// sees what goes with his words before Send. Read off the main thread, once per file.
struct ComposerThumb: View {
  let url: URL
  @State private var image: NSImage?
  static let side: CGFloat = 36

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: "doc").font(.body).foregroundStyle(.secondary)
      }
    }
    .frame(width: Self.side, height: Self.side)
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .task(id: url) {
      guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { image = nil; return }
      let u = url, px = Int(Self.side * 3)
      let cg = await Task.detached(priority: .userInitiated) { () -> CGImage? in
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                    kCGImageSourceThumbnailMaxPixelSize: px,
                                                                    kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        return cg
      }.value
      image = cg.map { NSImage(cgImage: $0, size: .zero) }
    }
  }
}
