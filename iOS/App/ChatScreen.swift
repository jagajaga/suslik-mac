import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import SuslikKit
import SuslikUI

// feature: chat.stream, chat.markdown, chat.outbox
// iOS only: the conversation itself. The Mac draws it with TGUIKit's AppKit table (its own row layouts and
// selection) and Android with Telegram X's; the iPhone's is SwiftUI over the same Store, Timeline and Markdown from
// SuslikKit, with the shared CardView, AvatarView and FileCache.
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
  /// The message a favourite or a search hit opened the chat at: scrolled to and marked for a moment.
  @State private var focused: Int64?
  // feature: chat.export
  /// The chat as Markdown, ready for the share sheet (Save to Files, Mail, …).
  @State private var exported: ExportedChat?
  @State private var exporting = false
  /// Why a chat tool did nothing (ChatTools.Failure), in an alert.
  @State private var failure: ChatTools.Failure?

  /// A message to open a chat at, by chat (Favourites, the chat list's message search): ChatScreen takes it when it opens.
  @MainActor static var focus: [Int64: Int64] = [:]

  private var chat: Chat? { store.chat(chatId) }
  private var entries: [TimelineEntry] {
    Timeline.entries(store.timeline(chatId), firstUnread: firstUnread)
  }

  var body: some View {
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
            MessageRow(message: e.message, chatId: chatId, store: store, open: open)
              .padding(focused == e.id ? 6 : 0)
              .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(focused == e.id ? 0.14 : 0)))
              .id(e.id)
          }
          if store.isThinking(chatId) {
            ThinkingRow(activity: store.activities[chatId])
              .id("thinking")
          }
          Color.clear.frame(height: 1).id("end")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
      }
      .defaultScrollAnchor(.bottom)
      .scrollDismissesKeyboard(.interactively)
      .onChange(of: entries.last?.id) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
      .onChange(of: endNudge) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
      .onChange(of: firstUnread) { _, id in if let id { proxy.scrollTo(id, anchor: .top) } }
      .onChange(of: focused) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
      .onChange(of: store.isThinking(chatId)) { _, on in if on { withAnimation { proxy.scrollTo("end", anchor: .bottom) } } }
    }
    .safeAreaInset(edge: .bottom) { composer }
    // feature: chats.tidy.hint
    // "Continue in …?" over a new chat, and Undo over one a combine just made; typing and sending go on under them.
    .safeAreaInset(edge: .top, spacing: 0) {
      if let chat { ChatTidyBars(store: store, chat: chat, open: open, back: back) }
    }
    .navigationTitle(chat?.displayTitle ?? String(localized: "New chat"))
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
          }
        }
      }
      // feature: chats.picture, chat.export
      // The chat's picture opens its tools (the Mac's Chat menu): Export as Markdown…, New Picture, Use Emoji Only.
      ToolbarItem(placement: .topBarTrailing) {
        if let chat {
          Menu {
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
    .sheet(item: $exported) { ShareSheet(items: [$0.url]).ignoresSafeArea() }
    .alert(failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK") { failure = nil }
    } message: { Text(failure?.reason ?? "") }
    .task(id: chatId) {
      // feature: chats.sync.drafts
      text = store.drafts[chatId]?.text ?? ""
      let lastRead = chat?.lastReadId ?? 0
      let unread = (chat?.unreadCount ?? 0) > 0
      await store.open(chatId)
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
    .onDisappear {
      if store.visibleChatId == chatId { store.visibleChatId = nil }
      // feature: chat.drafts
      store.drafts.set(ChatDraft(text: text), for: chatId)
    }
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

  // feature: chats.picture
  private func run(_ tool: @escaping @MainActor (Backend, Int64) async -> ChatTools.Failure?) {
    Task { failure = await tool(store.backend, chatId) }
  }

  /// The captures' chat tools (demo only): "chat-picture" a new picture made, "chat-export" the share sheet with the
  /// chat's Markdown, "chat-failed" his message the server refused (Resend and Delete), "chat-reading" a reply read aloud.
  private func demoTools() async {
    guard let screen = PhoneLaunch.current.screen, store.backend is DemoBackend else { return }
    switch screen {
    case "chat-picture": run(ChatTools.newPicture)
    case "chat-export": try? await Task.sleep(for: .milliseconds(600)); export()
    case "chat-failed":
      await (store.backend as? DemoBackend)?.refuseNextSend(String(localized: "This message is too long to send."))
      store.send(chatId: chatId, text: String(localized: "Can you book the table for Friday?"), files: [])
    case "chat-reading":
      try? await Task.sleep(for: .seconds(1))
      if let m = store.timeline(chatId).last(where: { $0.fromBot && !$0.text.isEmpty }) { ReadAloud.shared.start(m, backend: store.backend) }
    default: break
    }
  }

  private var canSend: Bool {
    (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty) && chat?.readOnly != true
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 8) {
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
      TextField("Message", text: $text, axis: .vertical)
        .lineLimit(1...6)
        .focused($typing)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
        .overlay(Capsule().strokeBorder(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5))
      Button(action: send) {
        Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
          .frame(width: 36, height: 36)
          .background(Circle().fill(canSend ? Color.accentColor : Color(uiColor: .systemGray4)))
      }
      .disabled(!canSend)
      .accessibilityLabel("Send")
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(.bar)
    // Pictures and files dragged in from another app (iPad, or a drag across apps on iPhone): into the composer too.
    .onDrop(of: [.item], isTargeted: nil) { providers in
      Task { files += await Self.copies(of: providers) }
      return true
    }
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
    guard !t.isEmpty || !files.isEmpty else { return }
    let sending = files
    text = ""; files = []
    store.drafts.remove(chatId)
    // The outbox keeps it until the server has it (offline too), idempotent per clientId; the files upload first.
    store.send(chatId: chatId, text: t, files: sending)
    // He is waiting for an answer: the moment to offer notifications (feature: notify.push).
    PhonePush.shared.messageSent()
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

  var body: some View {
    if message.fromBot {
      VStack(alignment: .leading, spacing: 8) {
        if !message.text.isEmpty { PhoneMarkdown(text: message.text) }
        if !message.attachments.isEmpty { AttachmentStrip(attachments: message.attachments) }
        if let card = message.card { CardView(card: card, chatId: chatId, store: store) }
        HStack(spacing: 10) {
          Text(When.time(Date(timeIntervalSince1970: message.date)))
          star
          // feature: chat.read_aloud
          // The shared button: play, pause, how far it got; Stop Reading in its menu and the message's.
          if !message.streaming && !message.text.isEmpty {
            ReadAloudButton(message: message, backend: store.backend)
              .frame(width: 32, height: 24).contentShape(Rectangle())
          }
        }
        .font(.caption2).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contextMenu { menu }
    } else {
      HStack {
        Spacer(minLength: MessageBubble.applies(message) ? 16 : 48)
        VStack(alignment: .trailing, spacing: 4) {
          if MessageBubble.applies(message) {
            OneBubble(message: message)
          } else {
            if !message.attachments.isEmpty { AttachmentStrip(attachments: message.attachments) }
            if !message.text.isEmpty {
            Text(Markdown.inline(message.text))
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

  /// In Favourites: a star by its time, as the Mac marks it.
  @ViewBuilder private var star: some View {
    if message.favourite { Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("In Favourites") }
  }

  /// The message's menu (the Mac's is its AppKit list's): Copy, Read Aloud, Favourites, Continue in New Chat, and
  /// Delete for one the server refused.
  @ViewBuilder private var menu: some View {
    // feature: chat.message_actions
    Button("Copy", systemImage: "doc.on.doc") { Platform.copy(CardView.plainText(message.text)) }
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
    // feature: chat.outbox.delete_failed
    // A message the server refused: given up on, out of the outbox and the chat (Store.discard), as the Mac's Delete.
    if message.delivery == "failed", let id = message.clientId {
      Divider()
      Button("Delete", systemImage: "trash", role: .destructive) { store.discard(clientId: id) }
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

// feature: chat.thinking
// iOS only: the bot at work under the last message (the Mac shows its steps in its AppKit list).
struct ThinkingRow: View {
  let activity: Activity?
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("Thinking…").font(.subheadline).foregroundStyle(.secondary)
      }
      ForEach((activity?.steps ?? []).suffix(3)) { s in
        Label(s.label, systemImage: s.status == "running" ? "circle.dotted" : "checkmark.circle")
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 4)
  }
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
