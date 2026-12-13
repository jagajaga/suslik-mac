import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import SuslikKit
import SuslikUI

// feature: chat.stream, chat.markdown, chat.outbox
// iOS only: the conversation itself. The Mac draws it with TGUIKit's AppKit table (its own row layouts and
// selection) and Android with Telegram X's; the iPhone's is SwiftUI over the same Store, Timeline and Markdown from
// SuslikKit, with the shared CardView, AvatarView, FileCache and the message box's shared pieces (ReplyBar,
// CommentsTray, MentionPicker, FindBar, the voice recorder).
struct ChatScreen: View {
  @Bindable var store: Store
  let chatId: Int64
  /// Opens another chat (the continue hint's), and goes back to the list (after Undo in a chat a combine made).
  var open: (Int64) -> Void = { _ in }
  var back: () -> Void = {}
  @State private var text = ""
  @FocusState private var typing: Bool
  /// Files put in the composer (copies in the composer's own folder, kept until the server has them). feature: chat.attach
  @State private var files: [URL] = []
  @State private var photos: [PhotosPickerItem] = []
  @State private var choosingPhotos = false
  @State private var choosingFiles = false
  /// The first reply he had not read when the chat opened: "New Messages" above it, and the chat opens there
  /// (feature: chat.reading_position).
  // feature: chat.reading_position
  @State private var firstUnread: Int64?
  /// The demo capture's send: to the end again once the sent message has its full height (a LazyVStack guesses first).
  @State private var endNudge = 0
  /// The message a favourite, a search hit, a reply's quote or Find in Chat points at: scrolled to and marked.
  @State private var focused: Int64?
  // feature: chat.export
  /// A file made for the share sheet: the chat or a message as Markdown, a message as a picture.
  @State private var exported: ExportedChat?
  @State private var exporting = false
  /// Why a chat tool did nothing (ChatTools.Failure), in an alert.
  @State private var failure: ChatTools.Failure?
  // feature: chat.mentions
  /// The @-mentions in [text] (UTF-16 ranges, as the server counts them), and where the caret is.
  @State private var mentions: [Mention] = []
  @State private var selection: TextSelection?
  @State private var picker: MentionPickerModel
  /// The "@…" being typed: what a picked mention replaces.
  @State private var trigger: MentionTrigger.Match?
  /// [text] was just set here (a mention put in, a draft or the last message taken back): its mentions are already right.
  @State private var settingText = false
  @State private var composerWidth: CGFloat = 0
  // feature: chat.reply
  @State private var replyTo: Message?
  /// The fragment a reply quotes (Reply with Quote), nil for the whole message.
  @State private var replyQuote: String?
  /// The message a kept draft replies to, until it is loaded (feature: chat.drafts).
  @State private var draftReplyId: Int64?
  // feature: chat.edit_last
  /// The last message taken back to correct: true when it had not gone yet (it is edited in place), false for a copy.
  @State private var editingLast: Bool?
  // feature: chat.find
  @State private var find = FindModel()
  @State private var finding = false
  // feature: chat.delete
  @State private var deleting: [Int64]?
  /// What a sheet over the chat shows: chats to forward to, a fragment to pick, a comment.
  @State private var sheet: ChatSheet?
  // feature: chat.widgets
  @State private var bigWidget: WidgetInfo?
  // feature: chat.message_actions, chat.inspector
  /// The messages picked in Select mode (nil when not selecting), and the chat's details sheet (ChatSelection, ChatInspector).
  @State private var picked: Set<Int64>?
  @State private var inspecting = false

  /// A message to open a chat at, by chat (Favourites, the chat list's message search): ChatScreen takes it when it opens.
  @MainActor static var focus: [Int64: Int64] = [:]

  init(store: Store, chatId: Int64, open: @escaping (Int64) -> Void = { _ in }, back: @escaping () -> Void = {}) {
    self.store = store; self.chatId = chatId; self.open = open; self.back = back
    _picker = State(initialValue: MentionPickerModel(backend: store.backend))
  }

  private var chat: Chat? { store.chat(chatId) }
  private var entries: [TimelineEntry] {
    // feature: chat.background_work
    // Finished background tasks go where they finished; running ones are cards at the end.
    Timeline.attach(store.backgroundTasks(chatId), to: Timeline.entries(store.timeline(chatId), firstUnread: firstUnread))
  }
  private var comments: [TextComment] { store.comments[chatId] ?? [] }

  var body: some View {
    dialogs(chrome(conversation))
  }

  /// The messages, with the message box under them and the find bar and the tidy hints over them.
  private var conversation: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          if store.hasOlder[chatId] == true {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
              .onAppear { Task { await store.loadOlder(chatId) } }
          }
          ForEach(entries) { e in
            if let day = e.day { DayLabel(text: day) }
            if e.id == firstUnread { NewMessagesLabel() }
            MessageRow(message: e.message, chatId: chatId, store: store, open: open, act: act)
              .padding(focused == e.id ? 6 : 0)
              .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(focused == e.id ? 0.14 : 0)))
              .pickable(e.id, picked: $picked)
              .id(e.id)
            ForEach(e.background) { w in BackgroundLine(work: w) }
          }
          // feature: chat.background_work
          ForEach(store.runningBackground(chatId)) { w in BackgroundCard(work: w, store: store) }
          // feature: chat.thinking
          if store.isThinking(chatId) {
            Group {
              if let a = store.activities[chatId] { ThinkingView(activity: a) } else { ActivityCard(headline: String(localized: "Thinking…"), steps: []) }
            }
            .id("thinking")
          }
          Color.clear.frame(height: 1).id("end")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
      }
      .defaultScrollAnchor(.bottom)
      .scrollDismissesKeyboard(.interactively)
      // feature: chat.text_size
      .modifier(ChatTextScaling(fixed: ChatTextSizeCapture.fixed))
      .onChange(of: entries.last?.id) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
      .onChange(of: endNudge) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
      .onChange(of: firstUnread) { _, id in if let id { proxy.scrollTo(id, anchor: .top) } }
      .onChange(of: focused) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
      .onChange(of: store.isThinking(chatId)) { _, on in if on { withAnimation { proxy.scrollTo("end", anchor: .bottom) } } }
    }
    .safeAreaInset(edge: .bottom) {
      // feature: chat.message_actions
      if picked != nil { PickedMessagesBar(store: store, chatId: chatId, picked: $picked, forward: { sheet = .forward($0) }, delete: { deleting = $0 }) } else { composer }
    }
    // feature: chats.tidy.hint
    // "Continue in …?" over a new chat, and Undo over one a combine just made; typing and sending go on under them.
    .safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 0) {
        // feature: chat.find
        if finding { FindBar(find: find, step: step, done: closeFind) }
        // feature: chat.meeting_context
        if let chat { ChatMeetingBar(store: store, chat: chat, open: open) }
        if let chat { ChatTidyBars(store: store, chat: chat, open: open, back: back) }
      }
    }
  }

  /// The title and the chat picture's menu.
  private func chrome(_ v: some View) -> some View {
    v.navigationTitle(chat?.displayTitle ?? String(localized: "New chat"))
    .navigationBarTitleDisplayMode(.inline)
    // The conversation has the whole screen: the composer sits at its foot, not over the tab bar.
    .toolbar(.hidden, for: .tabBar)
    .toolbar {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 0) {
          Text(chat?.displayTitle ?? String(localized: "New chat")).font(.headline).lineLimit(1)
          // feature: connection.status
          if !store.live && !AppRun.demo {
            Text("Connecting…").font(.caption).foregroundStyle(.secondary)
          } else if store.isThinking(chatId) {
            Text("thinking…").font(.caption).foregroundStyle(Color.accentColor)
          } else if store.typing.contains(chatId) {
            Text("typing…").font(.caption).foregroundStyle(Color.accentColor)
          } else if let working = store.backgroundSubtitle(chatId) {
            Text(working).font(.caption).foregroundStyle(.secondary)
          }
        }
        // feature: chat.inspector
        // The title opens what the chat is about (ChatInspectorSheet).
        .contentShape(Rectangle())
        .onTapGesture { inspecting = true }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows what this chat is about")
      }
      // feature: chats.picture, chat.export, chat.find, chat.edit_last
      // The chat's picture opens its tools (the Mac's Chat menu): Find in Chat, Edit Last Message, Export as
      // Markdown…, New Picture, Use Emoji Only.
      ToolbarItem(placement: .topBarTrailing) {
        if let chat {
          Menu {
            Button("Find in Chat", systemImage: "magnifyingglass") { openFind() }
            Button("Edit Last Message", systemImage: "pencil") { editLast() }
              .disabled(!text.isEmpty || !files.isEmpty || chat.readOnly)
            Divider()
            ChatToolButtons(chat: chat, export: export, newPicture: { run(ChatTools.newPicture) }, useEmoji: { run(ChatTools.useEmoji) })
          } label: {
            ZStack {
              AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 30)
              if exporting { ProgressView().controlSize(.small) }
            }
          }
          .accessibilityLabel("Chat Picture and Export")
          .accessibilityIdentifier("chat.tools")
        }
      }
    }
  }

  /// The sheets and questions over the chat, and what happens as it opens and closes.
  private func dialogs(_ v: some View) -> some View {
    v.sheet(item: $exported) { ShareSheet(items: [$0.url]).ignoresSafeArea() }
    .sheet(item: $sheet) { s in sheetView(s) }
    .modifier(ChatAboutSheets(store: store, chatId: chatId, inspecting: $inspecting, picked: $picked, open: open))
    // feature: chat.widgets
    .fullScreenCover(item: $bigWidget) { w in
      NavigationStack {
        WidgetFullView(info: w, chatId: chatId, store: store)
          .navigationTitle(w.title)
          .navigationBarTitleDisplayMode(.inline)
          .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { bigWidget = nil } } }
      }
    }
    // feature: chat.delete
    .confirmationDialog(deleting?.count == 1 ? "Delete this message?" : "Delete \(deleting?.count ?? 0) messages?",
                        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                        titleVisibility: .visible, presenting: deleting) { ids in
      Button("Delete", role: .destructive) { Task { await store.deleteMessages(chatId: chatId, ids: ids) } }
      Button("Cancel", role: .cancel) {}
    } message: { ids in
      Text(ids.count == 1 ? "It is deleted from this chat on all your devices." : "They are deleted from this chat on all your devices.")
    }
    .alert(failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK") { failure = nil }
    } message: { Text(failure?.reason ?? "") }
    // feature: chat.find
    .task(id: finding ? find.query : nil) {
      guard finding else { return }
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      await find.run(chatId: chatId, held: store.timeline(chatId), backend: store.backend)
      await show(find.current)
    }
    // A widget's "Edit Before Sending": its words into the message box.
    .onReceive(NotificationCenter.default.publisher(for: .suslikDraft)) { n in
      guard let d = n.object as? ComposerDraft, d.chatId == chatId else { return }
      setText(text.isEmpty ? d.text : text + "\n" + d.text)
      typing = true
    }
    .task(id: chatId) { await opened() }
    // feature: chat.drafts, chats.sync.drafts
    .modifier(ComposerDraftSync(store: store, chatId: chatId, draft: currentDraft, focused: typing,
                                arrived: { takeServerDraft() }, loaded: { showDraftReply() }))
    // feature: share_in
    // Files and a text file's words another app opened in Suslik (PhoneShareIn): into this composer, waiting for his
    // words. The words are the chat's draft too, so whichever of this and `opened` runs first, they show once.
    .task(id: store.incoming[chatId]?.files.count ?? -1) {
      guard let shared = store.incoming[chatId] else { return }
      store.incoming[chatId] = nil
      files.append(contentsOf: shared.files)
      if !shared.text.isEmpty, !text.contains(shared.text) { setText(text.isEmpty ? shared.text : text + "\n" + shared.text) }
    }
    .onDisappear {
      if store.visibleChatId == chatId { store.visibleChatId = nil }
      VoiceRecorder.shared.cancel()
      // feature: chat.drafts
      store.drafts.set(currentDraft, for: chatId)
      // Leaving the chat: its draft goes to the other devices now, not after the typing pause.
      store.composerFocused(chatId, false)
    }
  }

  /// The chat opens: the draft back in the box, the messages, and where it opens (a message asked for, or the first
  /// unread reply).
  private func opened() async {
    // feature: chats.sync.drafts, chat.drafts
    // The draft as he left it here or on another device: its words, mentions and the message it replies to.
    let d = store.drafts[chatId]
    setText(d?.text ?? "")
    mentions = MentionText.valid(d?.mentions ?? [], in: text)
    replyQuote = d?.replyTo == nil ? nil : d?.replyQuote
    files = ComposerDraftSync.kept(d?.files)
    draftReplyId = d?.replyTo
    let lastRead = chat?.lastReadId ?? 0
    let unread = (chat?.unreadCount ?? 0) > 0
    await store.open(chatId)
    if let rid = d?.replyTo { replyTo = store.timeline(chatId).first { $0.id == rid } }
    if replyTo != nil { draftReplyId = nil }
    if let at = Self.focus.removeValue(forKey: chatId) {
      // feature: chat.favourites, chats.search
      if await store.loadUntil(chatId, messageId: at) {
        try? await Task.sleep(for: .milliseconds(150))
        focused = at
        try? await Task.sleep(for: .seconds(2))
        withAnimation(.easeOut(duration: 0.4)) { focused = nil }
      }
    } else if unread { firstUnread = Timeline.firstUnread(store.timeline(chatId), after: lastRead) }
    await demoTools()
    // Captures (feature: chat.attach): "chat-attach" two pictures and a PDF waiting in the composer with text;
    // "chat-attach-sent" the same sent, one message with the text under the files.
    if let screen = PhoneLaunch.current.screen, screen.hasPrefix("chat-attach") {
      files = Self.demoFiles()
      text = "What is in these two pictures, and does the report agree?"
      if screen == "chat-attach-sent" {
        try? await Task.sleep(for: .milliseconds(500)); send()
        for _ in 0..<3 { try? await Task.sleep(for: .milliseconds(700)); endNudge += 1 }
      }
    }
  }

  /// What the message box holds, as a draft: the words with their mentions, the files picked and the message it
  /// replies to. The files stay on this iPhone (the other devices get the rest: DraftSync).
  private var currentDraft: ChatDraft {
    let reply = replyTo?.id ?? draftReplyId
    return ChatDraft(text: text, files: files, replyTo: reply, replyQuote: reply == nil ? nil : replyQuote,
                     mentions: MentionText.valid(mentions, in: text))
  }

  // feature: chats.sync.drafts
  /// Another device's draft the store took (he was not typing here): its words, mentions and reply into the box; the
  /// files picked here stay.
  private func takeServerDraft() {
    let d = store.drafts[chatId] ?? ChatDraft()
    setText(d.text)
    mentions = MentionText.valid(d.mentions ?? [], in: d.text)
    if d.replyTo != (replyTo?.id ?? draftReplyId) {
      replyTo = d.replyTo.flatMap { id in store.timeline(chatId).first { $0.id == id } }
      draftReplyId = replyTo == nil ? d.replyTo : nil
    }
    replyQuote = d.replyTo == nil ? nil : d.replyQuote
  }

  /// The message a kept draft replies to, once it is loaded: the reply bar shows it.
  private func showDraftReply() {
    guard replyTo == nil, let rid = draftReplyId, let m = store.timeline(chatId).first(where: { $0.id == rid }) else { return }
    replyTo = m
    draftReplyId = nil
  }

  // MARK: what a message's menu does

  private var act: MessageActs {
    MessageActs(
      reply: { m in replyTo = m; replyQuote = nil; typing = true },
      pick: { m in sheet = .fragment(m) },
      forward: { m in sheet = .forward([m]) },
      delete: { m in deleting = [m.id] },
      showReply: { id in Task { await show(id, fade: true) } },
      widget: { bigWidget = $0 },
      exportMarkdown: { m in share(ChatScreen.markdownFile(m, chat: chat?.displayTitle)) },
      exportPicture: { m in share(ChatScreen.pictureFile(m)) },
      select: { m in typing = false; picked = [m.id] })
  }

  @ViewBuilder private func sheetView(_ s: ChatSheet) -> some View {
    switch s {
    // feature: chat.forward
    case .forward(let list):
      // The chat they are in is a target too (a copy at the end of it), and so is a new chat.
      ChatPickerSheet(store: store, title: String(localized: "Forward to…"),
                      subtitle: list.count == 1 ? Markdown.preview(list[0].text, limit: 120) : String(localized: "\(list.count) messages"),
                      action: String(localized: "Forward"),
                      newChat: { Task { if let c = await store.forwardToNewChat(list) { open(c.id) } } }) { ids in
        store.forward(list, to: ids)
      }
    // feature: chat.comments.selection, chat.reply
    case .fragment(let m):
      FragmentPicker(message: m, comment: { quote in
        sheet = .comment(TextComment(chatId: chatId, messageId: m.id, quote: quote, text: "", messageDate: m.date, fromBot: m.fromBot))
      }, reply: { quote in
        sheet = nil
        replyTo = m; replyQuote = quote; typing = true
      })
    case .comment(let c):
      CommentEditor(comment: c) { words in
        var saved = c; saved.text = words
        if comments.contains(where: { $0.id == c.id }) { store.updateComment(saved) } else { store.addComment(saved) }
      }
    }
  }

  // MARK: find in chat (feature: chat.find)

  private func openFind() {
    finding = true
  }

  private func step(_ d: Int) {
    find.step(d)
    Task { await show(find.current) }
  }

  private func closeFind() {
    guard finding else { return }
    finding = false
    find.clear()
    focused = nil
  }

  /// [id] loaded (earlier pages first when it is further up), scrolled to and marked; [fade]: the mark goes after a moment.
  private func show(_ id: Int64?, fade: Bool = false) async {
    guard let id else { focused = nil; return }
    guard await store.loadUntil(chatId, messageId: id) else { return }
    focused = id
    guard fade else { return }
    try? await Task.sleep(for: .seconds(2))
    if focused == id { withAnimation(.easeOut(duration: 0.4)) { focused = nil } }
  }

  // MARK: edit the last message (feature: chat.edit_last)

  /// His last message back in the box to correct: one still waiting to go comes out of the outbox (edited in place),
  /// one already sent is copied (it goes as a new message), as ↑ in the Mac's empty composer.
  private func editLast() {
    guard text.isEmpty, files.isEmpty, let last = store.takeBackLastWithMentions(chatId) else { return }
    setText(last.text)
    mentions = MentionText.valid(last.mentions, in: last.text)
    editingLast = last.takenBack
    typing = true
  }

  // feature: chat.export
  private func export() {
    exporting = true
    Task {
      defer { exporting = false }
      do { exported = ExportedChat(url: try await ChatTools.exportFile(store.backend, chatId: chatId)) }
      catch { failure = ChatTools.exportFailure(error) }
    }
  }

  private func share(_ url: URL?) {
    if let url { exported = ExportedChat(url: url) }
  }

  // feature: chats.picture
  private func run(_ tool: @escaping @MainActor (Backend, Int64) async -> ChatTools.Failure?) {
    Task { failure = await tool(store.backend, chatId) }
  }

  /// The captures' chat tools (demo only): "chat-picture" a new picture made, "chat-export" the share sheet with the
  /// chat's Markdown, "chat-failed" his message the server refused (Resend and Delete), "chat-reading" a reply read
  /// aloud, "chat-reply" a reply being written, "chat-find" Find in Chat at a match, "chat-forward" the chats to
  /// forward to, "chat-comment" a comment waiting to go, "chat-mention" the @ picker open.
  private func demoTools() async {
    guard let screen = PhoneLaunch.current.screen, store.backend is DemoBackend else { return }
    let last = store.timeline(chatId).last(where: { $0.fromBot && !$0.text.isEmpty && $0.id > 0 })
    switch screen {
    case "chat-picture": run(ChatTools.newPicture)
    case "chat-export": try? await Task.sleep(for: .milliseconds(600)); export()
    case "chat-failed":
      await (store.backend as? DemoBackend)?.refuseNextSend(String(localized: "This message is too long to send."))
      store.send(chatId: chatId, text: String(localized: "Can you book the table for Friday?"), files: [])
    case "chat-reading":
      try? await Task.sleep(for: .seconds(1))
      if let last { ReadAloud.shared.start(last, backend: store.backend) }
    case "chat-reply":
      replyTo = last
      setText(String(localized: "Which of these is the cheapest?"))
    case "chat-find":
      finding = true
      find.query = String(localized: "the")
    case "chat-forward":
      if let last { sheet = .forward([last]) }
    case "chat-comment":
      if let last {
        let quote = String(last.text.prefix(60))
        store.addComment(TextComment(chatId: chatId, messageId: last.id, quote: quote, text: String(localized: "Is this still true?"),
                                     messageDate: last.date, fromBot: true))
      }
    case "chat-mention":
      setText("@")
      selection = TextSelection(insertionPoint: text.endIndex)
      typing = true
      takeTrigger()
    default: break
    }
  }

  // MARK: the message box

  private var canSend: Bool {
    (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty || !comments.isEmpty) && chat?.readOnly != true
  }

  /// The microphone instead of Send: nothing typed, picked or commented yet (or a recording under way).
  private var showsMic: Bool {
    chat?.readOnly != true && (text.isEmpty && files.isEmpty && comments.isEmpty || VoiceRecorder.shared.state != .idle)
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 8) {
      // feature: chat.mentions
      if trigger != nil, picker.isOpen {
        MentionPicker(model: picker, width: max(240, composerWidth), room: 320) { insert($0) }
      }
      // feature: chat.comments.selection
      if !comments.isEmpty {
        CommentsTray(comments: comments, edit: { sheet = .comment($0) }, remove: { store.removeComment($0) })
      }
      // feature: chat.reply
      if let r = replyTo { ReplyBar(message: r, quote: replyQuote) { replyTo = nil; replyQuote = nil; draftReplyId = nil } }
      // feature: chat.edit_last
      if let editingLast {
        Label(editingLast ? "Editing your unsent message" : "Your last message, to correct: it goes as a new message", systemImage: "pencil")
          .font(.caption).foregroundStyle(.secondary)
      }
      // feature: chat.voice
      if let e = VoiceRecorder.shared.error {
        Label(e, systemImage: "mic.slash").font(.caption).foregroundStyle(.secondary)
      }
      if !files.isEmpty { ComposerFilesRow(files: $files) }
      HStack(alignment: .bottom, spacing: 8) {
      // feature: chat.attach
      Menu {
        Button { choosingPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
        Button { choosingFiles = true } label: { Label("Files", systemImage: "folder") }
        // feature: chat.paste
        // A picture or file copied in another app: into the composer, sent with the text as one message.
        if UIPasteboard.general.hasImages || UIPasteboard.general.hasURLs {
          Button { files += Self.pasted() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
        }
      } label: {
        Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(.secondary)
          .frame(width: 36, height: 36)
          .background(Circle().fill(Color(uiColor: .secondarySystemBackground)))
      }
      .accessibilityLabel("Attach")
      if VoiceRecorder.shared.state != .idle {
        // feature: chat.voice
        RecordingBar(send: sendVoice)
          .frame(minHeight: 36)
          .padding(.horizontal, 12)
          .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
      } else {
        TextField("Message", text: $text, selection: $selection, axis: .vertical)
          .lineLimit(1...6)
          .focused($typing)
          .padding(.horizontal, 14).padding(.vertical, 9)
          .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
          .overlay(Capsule().strokeBorder(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5))
          .onChange(of: text) { old, new in textChanged(from: old, to: new) }
          .onChange(of: selection) { _, _ in takeTrigger() }
      }
      if showsMic {
        // feature: chat.voice
        // Tap to start and again to send, or hold and let go to send (the shared button the Mac's composer has).
        MicButton(disabled: chat?.readOnly == true, send: sendVoice)
          .frame(width: 36, height: 36)
          .background(Circle().fill(VoiceRecorder.shared.state == .recording ? Color.red.opacity(0.12) : Color(uiColor: .secondarySystemBackground)))
      } else {
        Button(action: send) {
          Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(Circle().fill(canSend ? Color.accentColor : Color(uiColor: .systemGray4)))
        }
        .disabled(!canSend)
        .accessibilityLabel("Send")
      }
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(.bar)
    .onGeometryChange(for: CGFloat.self) { $0.size.width - 24 } action: { composerWidth = $0 }
    .onChange(of: picker.givesUp) { _, gaveUp in if gaveUp { closePicker() } }
    // Pictures and files dragged in from another app (iPad, or a drag across apps on iPhone): into the composer too.
    .onDrop(of: [.item], isTargeted: nil) { providers in
      Task { files += await Self.copies(of: providers) }
      return true
    }
    // feature: chat.paste
    // A picture or file pasted from the box's own menu (long press ▸ Paste): into the composer as well.
    .modifier(ComposerPasting(active: typing) { providers in Task { files += await Self.copies(of: providers) } })
    .photosPicker(isPresented: $choosingPhotos, selection: $photos, maxSelectionCount: PendingSend.maxFiles, matching: .any(of: [.images, .videos]))
    .onChange(of: photos) { _, items in
      guard !items.isEmpty else { return }
      photos = []
      Task { files += await Self.copies(of: items) }
    }
    .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
      guard case .success(let urls) = result else { return }
      for u in urls {
        let open = u.startAccessingSecurityScopedResource()
        defer { if open { u.stopAccessingSecurityScopedResource() } }
        if let copy = try? ComposerFiles.standard.copy(u) { files.append(copy) }
      }
    }
  }

  // MARK: mentions (feature: chat.mentions)

  /// He typed: the mentions move with the words around them (one he edited into is gone), and the picker follows the "@".
  private func textChanged(from old: String, to new: String) {
    if settingText { settingText = false } else { mentions = MentionText.followed(mentions, from: old, to: new) }
    if new.isEmpty { editingLast = nil }
    takeTrigger()
  }

  /// Where the caret is, in UTF-16 units (the end when the field has not said).
  private var caret: Int {
    if let selection, case .selection(let r) = selection.indices, r.isEmpty, r.lowerBound <= text.endIndex {
      return text.utf16.distance(from: text.startIndex, to: r.lowerBound)
    }
    return text.utf16.count
  }

  /// The "@…" at the caret opens the picker (or changes its query); anything else closes it.
  private func takeTrigger() {
    if let m = MentionTrigger.active(in: text, caret: caret, tokens: mentions.map(\.range)) {
      trigger = m
      picker.chatId = chatId
      picker.update(query: m.query)
    } else if trigger != nil || picker.isOpen {
      closePicker()
    }
  }

  /// [text] set here (not typed): the mentions set with it stay as they are.
  private func setText(_ new: String) {
    guard new != text else { return }
    settingText = true
    text = new
  }

  private func closePicker() {
    trigger = nil
    picker.close()
  }

  /// The picked person, meeting, chat… in place of the "@…" typed, as "@Label " (a link when sent).
  private func insert(_ item: MentionItem) {
    guard let t = trigger else { return }
    let put = Self.inserting(item, at: t.range, in: text, mentions: mentions)
    setText(put.text)
    mentions = put.mentions
    selection = TextSelection(insertionPoint: String.Index(utf16Offset: put.caret, in: put.text))
    closePicker()
  }

  /// [text] with [item]'s token ("@Label" and a space) over [range], the mentions after it moved, and where the caret goes.
  static func inserting(_ item: MentionItem, at range: NSRange, in text: String, mentions: [Mention]) -> (text: String, mentions: [Mention], caret: Int) {
    let label = MentionText.cleanLabel(item.label)
    let token = "@" + label
    let put = token + " "
    let ns = text as NSString
    guard range.location != NSNotFound, range.location + range.length <= ns.length else { return (text, mentions, ns.length) }
    let out = ns.replacingCharacters(in: range, with: put)
    let delta = (put as NSString).length - range.length
    var list = mentions.filter { $0.offset + $0.length <= range.location || $0.offset >= range.location + range.length }
      .map { $0.offset >= range.location + range.length ? $0.shifted(by: delta) : $0 }
    list.append(Mention(type: item.type, ref: item.ref, label: label, offset: range.location, length: (token as NSString).length, t: item.t))
    return (out, MentionText.valid(list, in: out), range.location + (put as NSString).length)
  }
  /// The picked photos as files in the composer's folder (what the outbox uploads), in the order picked.
  private static func copies(of items: [PhotosPickerItem]) async -> [URL] {
    var out: [URL] = []
    for item in items {
      guard let data = try? await item.loadTransferable(type: Data.self), let folder = try? ComposerFiles.standard.newFolder() else { continue }
      let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
      let url = folder.appendingPathComponent("Photo.\(ext)")
      if (try? data.write(to: url)) != nil { out.append(url) }
    }
    return out
  }

  /// The captures' files: two pictures and a small PDF, in the composer's folder.
  private static func demoFiles() -> [URL] {
    var out: [URL] = []
    for (name, colors) in [("Harbour.png", [UIColor.systemTeal, .systemBlue]), ("Garden.png", [UIColor.systemGreen, .systemYellow])] {
      let image = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 360)).image { ctx in
        colors[0].setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 360))
        colors[1].setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 150, y: 90, width: 180, height: 180))
      }
      if let folder = try? ComposerFiles.standard.newFolder(), let data = image.pngData() {
        let url = folder.appendingPathComponent(name)
        if (try? data.write(to: url)) != nil { out.append(url) }
      }
    }
    if let folder = try? ComposerFiles.standard.newFolder() {
      let url = folder.appendingPathComponent("Quarterly report.pdf")
      let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
        ctx.beginPage()
        ("Quarterly report" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24)])
      }
      if (try? pdf.write(to: url)) != nil { out.append(url) }
    }
    return out
  }

  /// What the clipboard holds as files in the composer's folder: copied files as they are, else its pictures as PNGs.
  private static func pasted() -> [URL] {
    let pb = UIPasteboard.general
    var out = (pb.urls ?? []).filter(\.isFileURL).compactMap { try? ComposerFiles.standard.copy($0) }
    if out.isEmpty {
      for image in pb.images ?? [] {
        guard let data = image.pngData(), let folder = try? ComposerFiles.standard.newFolder() else { continue }
        let url = folder.appendingPathComponent("Pasted Image.png")
        if (try? data.write(to: url)) != nil { out.append(url) }
      }
    }
    return out
  }

  /// Dropped items as files in the composer's folder, in the order dropped (each copied while the system still holds it).
  private static func copies(of providers: [NSItemProvider]) async -> [URL] {
    var out: [URL] = []
    for p in providers {
      let type = p.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) ?? false } ?? UTType.data.identifier
      let url: URL? = await withCheckedContinuation { done in
        _ = p.loadFileRepresentation(forTypeIdentifier: type) { file, _ in
          guard let file, let folder = try? ComposerFiles.standard.newFolder() else { done.resume(returning: nil); return }
          let name = ComposerFiles.name(suggested: p.suggestedName, file: file)
          let dest = folder.appendingPathComponent(name)
          done.resume(returning: (try? FileManager.default.copyItem(at: file, to: dest)) != nil ? dest : nil)
        }
      }
      if let url { out.append(url) }
    }
    return out
  }


  private func send() {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty || !files.isEmpty || !comments.isEmpty else { return }
    let sending = files
    let r = replyTo.map { ReplyTo(messageId: $0.id, quote: replyQuote) }
    // The mentions as they stand in the words typed (the store trims the words and moves them with it).
    let said = MentionText.valid(mentions, in: text)
    let words = text
    setText(""); files = []; mentions = []; replyTo = nil; replyQuote = nil; editingLast = nil; draftReplyId = nil
    closePicker()
    store.drafts.remove(chatId)
    // The outbox keeps it until the server has it (offline too), idempotent per clientId; the files upload first.
    // Pending comments go with it (the words are the overall note).
    store.send(chatId: chatId, text: words, files: sending, replyTo: r, mentions: said)
    // He is waiting for an answer: the moment to offer notifications (feature: notify.push).
    PhonePush.shared.messageSent()
  }

  // feature: chat.voice
  /// A recorded voice message (Ogg/Opus): sent at once, as a reply when one is being written.
  private func sendVoice(_ url: URL) {
    let r = replyTo.map { ReplyTo(messageId: $0.id, quote: replyQuote) }
    store.send(chatId: chatId, text: "", files: [url], replyTo: r)
    replyTo = nil; replyQuote = nil
    PhonePush.shared.messageSent()
  }

  // MARK: a message exported (feature: chat.export)

  /// One message as Markdown, in a file for the share sheet: who wrote it and when, then its words.
  static func markdownFile(_ m: Message, chat: String?) -> URL? {
    let who = m.fromBot ? "Суслик" : String(localized: "You")
    let when = When.date(Date(timeIntervalSince1970: m.date)) + " " + When.time(Date(timeIntervalSince1970: m.date))
    var body = "**\(who)** · \(when)\n\n" + MentionText.markdown(m.text, mentions: m.mentions)
    let files = m.attachments.map(\.name)
    if !files.isEmpty { body += "\n\n" + files.map { "- \($0)" }.joined(separator: "\n") }
    return write(Data((body + "\n").utf8), named: Self.fileName(chat, ext: "md"))
  }

  /// One message as a picture of its bubble (or the reply, full width), for the share sheet.
  @MainActor static func pictureFile(_ m: Message) -> URL? {
    let content = MessagePicture(message: m)
    let r = ImageRenderer(content: content)
    r.scale = 3
    guard let image = r.uiImage, let data = image.pngData() else { return nil }
    return write(data, named: Self.fileName(nil, ext: "png"))
  }

  /// "<chat> – message.md", or "Message.png": a name the share sheet shows and Files keeps.
  static func fileName(_ chat: String?, ext: String) -> String {
    let base = chat.map { String(localized: "\($0) – message") } ?? String(localized: "Message")
    let clean = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    return "\(clean.prefix(80)).\(ext)"
  }

  /// [data] in a folder of its own under the temporary folder (the share sheet reads it from there).
  private static func write(_ data: Data, named name: String) -> URL? {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-export-\(UUID().uuidString)", isDirectory: true)
    guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
    let url = folder.appendingPathComponent(name)
    return (try? data.write(to: url)) != nil ? url : nil
  }
}

/// What a message's menu and its parts ask the chat for.
struct MessageActs {
  var reply: (Message) -> Void = { _ in }
  /// Pick a fragment of it: to comment on, or to reply quoting it.
  var pick: (Message) -> Void = { _ in }
  var forward: (Message) -> Void = { _ in }
  var delete: (Message) -> Void = { _ in }
  /// The message a reply quotes, scrolled to.
  var showReply: (Int64) -> Void = { _ in }
  var widget: (WidgetInfo) -> Void = { _ in }
  var exportMarkdown: (Message) -> Void = { _ in }
  var exportPicture: (Message) -> Void = { _ in }
  /// Select Messages: Select mode with this one picked (feature: chat.message_actions).
  var select: (Message) -> Void = { _ in }
}

/// The sheets over the chat, one at a time.
enum ChatSheet: Identifiable {
  case forward([Message])
  case fragment(Message)
  case comment(TextComment)

  var id: String {
    switch self {
    case .forward(let l): "forward-" + l.map { String($0.id) }.joined(separator: ",")
    case .fragment(let m): "fragment-\(m.id)"
    case .comment(let c): "comment-" + c.id
    }
  }
}

// feature: chat.comments.selection, chat.reply
// iOS only: a message's words in UIKit's own text view, to pick a fragment of them with the iPhone's selection handles
// (SwiftUI's Text selection says nothing of what is picked); the Mac picks in its own list's text.
struct FragmentPicker: View {
  let message: Message
  let comment: (String) -> Void
  let reply: (String) -> Void
  @State private var picked = ""
  @Environment(\.dismiss) private var dismiss

  private var quote: String { picked.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 10) {
        Text("Select the words to comment on or quote.").font(.footnote).foregroundStyle(.secondary)
        SelectableMessageText(text: message.text, picked: $picked)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
        HStack {
          Button { reply(quote.isEmpty ? message.text : quote) } label: { Label("Reply with Quote", systemImage: "arrowshape.turn.up.left") }
            .buttonStyle(.bordered)
          Spacer()
          Button { comment(quote) } label: { Label("Comment…", systemImage: "text.bubble") }
            .buttonStyle(.borderedProminent)
            .disabled(quote.isEmpty)
        }
      }
      .padding()
      .navigationTitle(message.fromBot ? "Суслик" : String(localized: "You"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
  }
}

// iOS only: UIKit's read-only text view with the system's selection handles, saying what is selected (FragmentPicker).
struct SelectableMessageText: UIViewRepresentable {
  let text: String
  @Binding var picked: String

  func makeCoordinator() -> Coordinator { Coordinator(picked: $picked) }

  func makeUIView(context: Context) -> UITextView {
    let v = UITextView()
    v.isEditable = false
    v.isSelectable = true
    v.backgroundColor = .clear
    v.font = UIFont.preferredFont(forTextStyle: .body)
    v.adjustsFontForContentSizeCategory = true
    v.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
    v.text = CardView.plainText(text)
    v.delegate = context.coordinator
    return v
  }

  func updateUIView(_ v: UITextView, context: Context) {}

  final class Coordinator: NSObject, UITextViewDelegate {
    let picked: Binding<String>
    init(picked: Binding<String>) { self.picked = picked }

    func textViewDidChangeSelection(_ v: UITextView) {
      let r = v.selectedRange
      picked.wrappedValue = r.length > 0 ? (v.text as NSString).substring(with: r) : ""
    }
  }
}

// feature: chat.export
// iOS only: a message drawn for Export as Picture (ImageRenderer): his in the accent bubble, the bot's reply full width,
// on the page's background; the Mac has no picture export yet.
struct MessagePicture: View {
  let message: Message

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(message.fromBot ? "Суслик" : String(localized: "You")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if message.fromBot {
        PhoneMarkdown(text: message.text)
      } else {
        HStack {
          Spacer(minLength: 40)
          Text(Markdown.inline(message.text))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor))
        }
      }
      Text(When.time(Date(timeIntervalSince1970: message.date))).font(.caption2).foregroundStyle(.secondary)
    }
    .padding(16)
    .frame(width: 390, alignment: .leading)
    .background(Color(uiColor: .systemBackground))
  }
}

// iOS only: the files waiting in the iPhone's composer, a removable tile each (the Mac's composer is AppKit's).
struct ComposerFilesRow: View {
  @Binding var files: [URL]

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(files, id: \.self) { f in
          HStack(spacing: 6) {
            if let image = UIImage(contentsOfFile: f.path) {
              Image(uiImage: image).resizable().scaledToFill().frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
              Image(systemName: "doc").frame(width: 36, height: 36)
            }
            Text(f.lastPathComponent).font(.caption).lineLimit(1).frame(maxWidth: 120, alignment: .leading)
            Button { files.removeAll { $0 == f } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
              .buttonStyle(.plain).accessibilityLabel("Remove \(f.lastPathComponent)")
          }
          .padding(.horizontal, 8).padding(.vertical, 4)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
        }
      }
    }
  }
}

// iOS only: the day between messages in the iPhone's conversation (the Mac's is a TGUIKit row).
struct DayLabel: View {
  let text: String
  var body: some View {
    Text(text).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      .padding(.horizontal, 10).padding(.vertical, 3)
      .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
      .frame(maxWidth: .infinity)
      .padding(.vertical, 4)
  }
}

// iOS only: the unread line in the iPhone's conversation (the Mac's is a TGUIKit row).
struct NewMessagesLabel: View {
  var body: some View {
    HStack(spacing: 8) {
      Rectangle().fill(Color.accentColor.opacity(0.4)).frame(height: 1)
      Text("New Messages").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor).fixedSize()
      Rectangle().fill(Color.accentColor.opacity(0.4)).frame(height: 1)
    }
    .padding(.vertical, 6)
  }
}

// iOS only: one message in the iPhone's conversation: his in a bubble on the right, the bot's full width on the left,
// as the Mac lays them out in its AppKit rows.
struct MessageRow: View {
  let message: Message
  let chatId: Int64
  let store: Store
  /// Opens another chat (the one Continue in New Chat made).
  var open: (Int64) -> Void = { _ in }
  var act = MessageActs()
  /// A finished turn's steps shown (feature: chat.thinking).
  @State private var stepsOpen = false

  /// Voice messages: their own player (feature: chat.voice). The other files: the strip or the bubble.
  private var voices: [Attachment] { message.attachments.filter(MessageBubble.isVoice) }
  private var others: [Attachment] { message.attachments.filter { !MessageBubble.isVoice($0) } }

  var body: some View {
    if message.fromBot {
      VStack(alignment: .leading, spacing: 8) {
        // feature: chat.thinking
        // "Thought for 14 s ›": the steps of a turn this iPhone saw.
        if message.id > 0, let run = store.finishedRun(chatId: chatId, messageId: message.id) { ThoughtLine(run: run, open: $stepsOpen) }
        replyHeader
        // feature: chat.skill_notices
        // A "💾 Learned" notice's skill names are links to the skill's page (SkillScreen).
        if !message.text.isEmpty { PhoneMarkdown(text: SkillNotice.linkify(message.text, dateSec: message.date)) }
        ForEach(voices) { a in VoiceAttachmentView(attachment: a, backend: store.backend) }
        if !others.isEmpty { AttachmentStrip(attachments: others) }
        if let card = message.card { CardView(card: card, chatId: chatId, store: store) }
        // feature: chat.widgets
        if !message.streaming, let w = WidgetInfo(message.widget) {
          WidgetBlock(info: w, chatId: chatId, store: store) { act.widget(w) }
        }
        // feature: chat.sources, chat.answer_row, chat.read_aloud
        // The sources' chips and the shared answer row (Read Aloud's button with its progress in it).
        AnswerFooter(message: message, store: store, act: act, stepsOpen: $stepsOpen)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contextMenu { menu }
    } else {
      HStack {
        Spacer(minLength: MessageBubble.applies(message) ? 16 : 48)
        VStack(alignment: .trailing, spacing: 4) {
          replyHeader
          ForEach(voices) { a in VoiceAttachmentView(attachment: a, backend: store.backend, onAccent: true) }
          if MessageBubble.applies(message) {
            OneBubble(message: message)
          } else {
            if !others.isEmpty { AttachmentStrip(attachments: others) }
            if !message.text.isEmpty {
            // feature: chat.mentions
            // His @-mentions as links to what they name.
            Text(Markdown.inline(MentionText.markdown(message.text, mentions: message.mentions)))
              .foregroundStyle(.white)
              .tint(.white)
              .padding(.horizontal, 12).padding(.vertical, 8)
              .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor))
              .textSelection(.enabled)
            }
          }
          delivery
        }
      }
      .contextMenu { menu }
    }
  }

  // feature: chat.reply
  /// What this message replies to: the quote or the start of the original; a tap scrolls to it.
  @ViewBuilder private var replyHeader: some View {
    if let r = message.replyTo, let chat = store.chat(chatId) {
      ReplyHeader(reply: r, chat: chat, store: store) { act.showReply(r.messageId) }
    }
  }

  /// In Favourites: a star by its time, as the Mac marks it.
  @ViewBuilder private var star: some View {
    if message.favourite { Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("In Favourites") }
  }

  /// The message's menu (the Mac's is its AppKit list's): Reply, Copy, Comment or Quote, Forward, Read Aloud,
  /// Favourites, Continue in New Chat, Export, and Delete.
  @ViewBuilder private var menu: some View {
    // feature: chat.reply
    if message.id > 0 {
      Button("Reply", systemImage: "arrowshape.turn.up.left") { act.reply(message) }
    }
    // feature: chat.message_actions
    Button("Copy", systemImage: "doc.on.doc") { Platform.copy(CardView.plainText(message.text)) }
    if message.id > 0 {
      Button("Select Messages", systemImage: "checkmark.circle") { act.select(message) }
    }
    // feature: chat.comments.selection
    if message.id > 0 && !message.text.isEmpty {
      Button("Comment or Quote…", systemImage: "text.bubble") { act.pick(message) }
    }
    // feature: chat.forward
    if message.id > 0 {
      Button("Forward…", systemImage: "arrowshape.turn.up.right") { act.forward(message) }
    }
    // feature: chat.read_aloud
    if message.fromBot && !message.streaming && !message.text.isEmpty {
      if ReadAloud.shared.phase(of: message) == .idle {
        Button("Read Aloud", systemImage: "speaker.wave.2") { ReadAloud.shared.start(message, backend: store.backend) }
      } else {
        Button("Stop Reading", systemImage: "stop.fill") { ReadAloud.shared.stop() }
      }
    }
    // feature: chat.favourites
    // Starred on the server (offline: kept and sent when it is back), as Add to Favourites on the Mac and Android.
    if message.id > 0 {
      Button(message.favourite ? "Remove from Favourites" : "Add to Favourites", systemImage: message.favourite ? "star.slash" : "star") {
        let m = message, store = store
        Task { await store.setFavourite(m, !m.favourite) }
      }
    }
    // feature: chats.new_thread
    // This message and what follows it, in a new chat that opens once the server has made it (offline: says so).
    if message.id > 0 {
      Button(NewThreadMenu.title, systemImage: NewThreadMenu.symbol) {
        let m = message, store = store, open = open
        Task { if let id = await store.startNewThread(from: m) { open(id) } }
      }
    }
    // feature: chat.export
    // This message alone, as Markdown or as a picture of it, through the share sheet (Android's Export).
    if message.id > 0 && !message.text.isEmpty {
      Menu {
        Button("As Markdown", systemImage: "doc.text") { act.exportMarkdown(message) }
        Button("As Picture", systemImage: "photo") { act.exportPicture(message) }
      } label: { Label("Export", systemImage: "square.and.arrow.up") }
    }
    // feature: chat.outbox.delete_failed
    // A message the server refused: given up on, out of the outbox and the chat (Store.discard), as the Mac's Delete.
    if message.delivery == "failed", let id = message.clientId {
      Divider()
      Button("Delete", systemImage: "trash", role: .destructive) { store.discard(clientId: id) }
    } else if message.id > 0 {
      // feature: chat.delete
      // Deleted from the chat on every device, once he says so.
      Divider()
      Button("Delete…", systemImage: "trash", role: .destructive) { act.delete(message) }
    }
  }

  /// His message's state: the time, "Sending…" while it waits in the outbox, the reason and Resend when it failed.
  @ViewBuilder private var delivery: some View {
    switch message.delivery {
    case "sending"?:
      Label("Sending…", systemImage: "clock").font(.caption2).foregroundStyle(.secondary)
    case "failed"?:
      HStack(spacing: 8) {
        Label(message.deliveryError?.error ?? String(localized: "Not sent"), systemImage: "exclamationmark.circle.fill")
          .font(.caption2).foregroundStyle(SecretsBadge.badText)
        if let id = message.clientId {
          Button("Resend") { store.retry(clientId: id) }.font(.caption2.weight(.semibold))
          // feature: chat.outbox.delete_failed
          Button("Delete", role: .destructive) { store.discard(clientId: id) }.font(.caption2.weight(.semibold))
        }
      }
    case "waiting"?:
      Label("Waiting for Suslik", systemImage: "hourglass").font(.caption2).foregroundStyle(.secondary)
    default:
      HStack(spacing: 6) {
        star
        Text(When.time(Date(timeIntervalSince1970: message.date)))
      }
      .font(.caption2).foregroundStyle(.secondary)
    }
  }
}

// feature: chat.export
/// The chat's exported Markdown file, for the share sheet.
struct ExportedChat: Identifiable {
  let url: URL
  var id: URL { url }
}

// iOS only: the system's share sheet (UIActivityViewController) for a file made on the spot; ShareLink needs the file
// before the menu opens, and the export is the server's answer to the tap. The Mac saves with its save panel instead.
struct ShareSheet: UIViewControllerRepresentable {
  let items: [Any]
  func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// iOS only: a bot reply's Markdown in SwiftUI text (the Mac's MarkdownView is built on AppKit's text view for its
// selection); the blocks and the inline styles are SuslikKit's Markdown, the same on both.
struct PhoneMarkdown: View {
  let text: String
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // feature: chat.code, chat.tables, chat.long_messages
      // Every block of a reply, however long, in one message: code wrapped in monospace, tables drawn (no viewers yet).
      ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, b in block(b) }
    }
    // feature: chat.selection.text
    .textSelection(.enabled)
  }

  @ViewBuilder private func block(_ b: MarkdownBlock) -> some View {
    switch b {
    case .paragraph(let s):
      Text(Markdown.inline(s)).fixedSize(horizontal: false, vertical: true)
    case .heading(let level, let s):
      Text(Markdown.inline(s)).font(level == 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
    case .code(_, let code):
      // Wrapped, not scrolled sideways: no line is cut at the screen's edge.
      Text(code).font(.system(.footnote, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
    case .bullet(let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, i in
          HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•"); Text(Markdown.inline(i)).fixedSize(horizontal: false, vertical: true) }
        }
      }
    case .numbered(let start, let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { n, i in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "\(start + n).").monospacedDigit()
            Text(Markdown.inline(i)).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    case .quote(let s):
      Text(Markdown.inline(s)).foregroundStyle(.secondary)
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor.opacity(0.6)).frame(width: 3) }
    case .rule:
      Divider()
    case .table(let t):
      ScrollView(.horizontal, showsIndicators: false) {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
          GridRow { ForEach(Array(t.header.enumerated()), id: \.offset) { _, h in Text(Markdown.inline(h)).bold() } }
          Divider()
          ForEach(Array(t.rows.enumerated()), id: \.offset) { _, r in
            GridRow { ForEach(Array(r.enumerated()), id: \.offset) { _, c in Text(Markdown.inline(c)) } }
          }
        }
        .font(.footnote)
        .padding(10)
      }
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
    }
  }
}

// iOS only: a message's files on the iPhone (pictures through the shared FileCache; the Mac uses Quick Look).
struct AttachmentStrip: View {
  let attachments: [Attachment]
  @Environment(\.backend) private var backend

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(attachments) { a in
        if a.isImage { PictureTile(attachment: a) }
        else {
          Label(a.name, systemImage: "doc").font(.subheadline).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
        }
      }
    }
  }
}

// feature: chat.attach
// iOS only: his message with files and text as one bubble (MessageBubble, the same sizes as the Mac's): the pictures
// on top (one at its own shape, more as a grid of thumbnails), the files as rows, the text last; the time under it.
struct OneBubble: View {
  let message: Message

  var body: some View {
    let pictures = MessageBubble.pictures(message)
    let files = MessageBubble.files(message)
    let cells = MessageBubble.cells(pictures, width: MessageBubble.innerWidth)
    VStack(alignment: .leading, spacing: MessageBubble.gap) {
      if !pictures.isEmpty {
        ZStack(alignment: .topLeading) {
          ForEach(Array(pictures.enumerated()), id: \.element.fileId) { i, a in
            PictureTile(attachment: a, cell: cells[i].size).offset(x: cells[i].minX, y: cells[i].minY)
          }
        }
        .frame(width: MessageBubble.innerWidth, height: MessageBubble.picturesHeight(pictures, width: MessageBubble.innerWidth), alignment: .topLeading)
      }
      ForEach(files) { a in
        HStack(spacing: 10) {
          Image(systemName: "doc.fill").font(.title3).foregroundStyle(.white).frame(width: 34, height: 34)
          VStack(alignment: .leading, spacing: 1) {
            Text(a.name).font(.subheadline).lineLimit(1).truncationMode(.middle).foregroundStyle(.white)
            Text(a.missing ? String(localized: "No longer on the server") : ByteCountFormatter.string(fromByteCount: a.size, countStyle: .file))
              .font(.caption).foregroundStyle(.white.opacity(0.8))
          }
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(width: MessageBubble.innerWidth, height: MessageBubble.fileRow, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MessageBubble.innerRadius, style: .continuous).fill(.white.opacity(0.16)))
      }
      if !message.text.isEmpty {
        Text(Markdown.inline(message.text))
          .foregroundStyle(.white)
          .tint(.white)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 4)
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
      }
    }
    .padding(MessageBubble.inset)
    .frame(width: MessageBubble.width)
    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor))
  }
}

// feature: chat.images
// iOS only: one picture in a message, whole (never cropped), from the shared FileCache.
struct PictureTile: View {
  let attachment: Attachment
  /// A thumbnail filling this box (his one bubble, OneBubble), cropped to it; nil: the whole picture.
  var cell: CGSize? = nil
  @Environment(\.backend) private var backend
  @State private var image: UIImage?

  private var ratio: CGFloat {
    attachment.width > 0 && attachment.height > 0 ? CGFloat(attachment.width) / CGFloat(attachment.height) : 4 / 3
  }

  var body: some View {
    if let cell {
      Group {
        if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fill) }
        else { Rectangle().fill(.white.opacity(0.2)) }
      }
      .frame(width: cell.width, height: cell.height)
      .clipShape(RoundedRectangle(cornerRadius: MessageBubble.innerRadius, style: .continuous))
      .task(id: attachment.fileId) { await load() }
    } else {
      whole
    }
  }

  private func load() async {
    guard let backend, let u = try? await FileCache.shared.url(for: attachment, backend: backend) else { return }
    image = UIImage(contentsOfFile: u.path)
  }

  private var whole: some View {
    Group {
      if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) }
      else { RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: .secondarySystemBackground)).aspectRatio(ratio, contentMode: .fit) }
    }
    .frame(maxWidth: 260)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .task(id: attachment.fileId) {
      guard let backend, let u = try? await FileCache.shared.url(for: attachment, backend: backend) else { return }
      image = UIImage(contentsOfFile: u.path)
    }
  }
}
