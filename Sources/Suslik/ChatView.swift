import SwiftUI
import UniformTypeIdentifiers
import SuslikKit

/// One chat: messages (bot replies full width, the owner's in bubbles of the system accent colour), the bot's thinking steps while it
/// works, and the composer (text, files by drag & drop / paste / the + button, reply bar).
struct ChatView: View {
  let store: Store
  let chat: Chat
  /// A message to bring into view and briefly highlight (from Favourites or Files).
  var focus: Int64?
  @Binding var inspector: InspectorTarget?
  @State private var highlighted: Int64?
  /// Whether the end of the chat is in view: new text follows it only then (owner, 2026-11-16: "when new text is
  /// appearing, don't block the scroll"), as in Messages.
  @State private var atBottom = true
  @State private var draft = ""
  @State private var files: [URL] = []
  @State private var replyTo: Message?
  /// The selected fragment a reply quotes ("Reply with Quote"), nil for the whole message.
  @State private var replyQuote: String?
  /// A comment being written or edited (its quote shown above the field).
  @State private var editing: TextComment?
  @State private var dropTargeted = false

  init(store: Store, chat: Chat, focus: Int64? = nil, inspector: Binding<InspectorTarget?>) {
    self.store = store; self.chat = chat; self.focus = focus; _inspector = inspector
  }

  private var timeline: [Message] { store.timeline(chat.id) }

  var body: some View {
    conversation
    .frame(minWidth: 380)
    // suslik:// links in replies: people and meetings open on the right, chats open in the list.
    .environment(\.openURL, OpenURLAction { url in
      switch SuslikLink(url) {
      case .person(let pid): inspector = .person(pid); return .handled
      case .meeting(let id): inspector = .meeting(id); return .handled
      case .chat(let id): NotificationCenter.default.post(name: .suslikShow, object: "chat:\(id)"); return .handled
      case nil: return .systemAction
      }
    })
    .navigationTitle(chat.displayTitle)
    .navigationSubtitle(store.typing.contains(chat.id) ? "typing…" : "")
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
    .onDisappear { if store.visibleChatId == chat.id { store.visibleChatId = nil } }
    .sheet(item: $editing) { c in
      CommentEditor(comment: c) { text in
        var saved = c; saved.text = text
        if store.comments[chat.id]?.contains(where: { $0.id == c.id }) == true { store.updateComment(saved) } else { store.addComment(saved) }
      }
    }
  }

  private var conversation: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          if store.hasOlder[chat.id] == true {
            Button("Load earlier messages") { Task { await store.loadOlder(chat.id) } }
              .buttonStyle(.borderless).frame(maxWidth: .infinity)
          }
          ForEach(timeline) { m in
            MessageRow(message: m, chat: chat, store: store, onReply: { replyTo = m; replyQuote = nil },
                       onComment: { editing = $0 }, onQuote: { msg, q in replyTo = msg; replyQuote = q })
              .equatable()
              .padding(highlighted == m.id ? 6 : 0)
              .background(RoundedRectangle(cornerRadius: 14).fill(Color.accentColor.opacity(highlighted == m.id ? 0.12 : 0)))
              .id(m.id)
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
      .defaultScrollAnchor(.bottom, for: .initialOffset)  // opens at the end; growth does not pull the view down
      .onScrollGeometryChange(for: Bool.self) { g in
        g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 60
      } action: { _, bottom in atBottom = bottom }
      .onChange(of: timeline.last?.text) { _, _ in if highlighted == nil, atBottom { proxy.scrollTo("bottom", anchor: .bottom) } }
      .task(id: store.messages[chat.id]?.count ?? -1) {
        guard let focus, highlighted == nil, store.messages[chat.id]?.contains(where: { $0.id == focus }) == true else { return }
        highlighted = focus
        try? await Task.sleep(nanoseconds: 150_000_000)
        withAnimation { proxy.scrollTo(focus, anchor: .center) }
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        withAnimation(.easeOut(duration: 0.6)) { highlighted = -1 }
      }
      .onChange(of: store.activities[chat.id]?.steps.count) { _, _ in if atBottom { proxy.scrollTo("bottom", anchor: .bottom) } }
    }
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 6) {
      if let pending = store.comments[chat.id], !pending.isEmpty {
        CommentsTray(comments: pending, edit: { editing = $0 }, remove: { store.removeComment($0) })
          .padding(.horizontal, 20)
          .frame(maxWidth: 900)
      }
      Composer(text: $draft, files: $files, replyTo: $replyTo, readOnly: chat.readOnly, hasComments: !(store.comments[chat.id]?.isEmpty ?? true), send: send,
               editLast: { store.takeBackLast(chat.id) })
        .padding(.horizontal, 20).padding(.bottom, 14)
        .frame(maxWidth: 900)
      }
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

  private func send() {
    atBottom = true  // his own message: follow it to the end
    let r = replyTo.map { ReplyTo(messageId: $0.id, quote: replyQuote) }
    store.send(chatId: chat.id, text: draft, files: files, replyTo: r)
    draft = ""; files = []; replyTo = nil; replyQuote = nil
  }
}

/// Equatable by what it shows: while the bot streams, only the growing reply is redrawn, not every message above it
/// (its closures made SwiftUI rebuild and re-parse every row on every word: the lag the owner saw, 2026-11-16).
struct MessageRow: View, Equatable {
  nonisolated static func == (a: MessageRow, b: MessageRow) -> Bool {
    // Not the whole chat: its last-message preview changes with every streamed word.
    a.message == b.message && a.chat.id == b.chat.id && a.chat.displayTitle == b.chat.displayTitle
  }

  let message: Message
  let chat: Chat
  let store: Store
  let onReply: () -> Void
  var onComment: (TextComment) -> Void = { _ in }
  var onQuote: (Message, String) -> Void = { _, _ in }
  @State private var hover = false

  var body: some View {
    HStack(alignment: .top) {
      if !message.fromBot { Spacer(minLength: 80) }
      VStack(alignment: message.fromBot ? .leading : .trailing, spacing: 6) {
        if let r = message.replyTo { ReplyHeader(reply: r, chat: chat, store: store) }
        // The bot's pictures are part of its message document (selectable with the text); other files are tiles.
        let tiles = message.fromBot ? message.attachments.filter { !($0.isImage && !$0.missing) } : message.attachments
        if !tiles.isEmpty { AttachmentsView(attachments: tiles, store: store) }
        if message.fromBot {
          MessageDocument(text: message.text, images: message.attachments.filter { $0.isImage && !$0.missing })
          if message.streaming { StreamingCaret() }
          if let card = message.card, !message.streaming { CardView(card: card, chatId: chat.id, store: store).id(card.id + card.state) }
        } else if !message.text.isEmpty {
          SelectableText(text: Markdown.inline(message.text), color: .white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor))
        }
        Meta(message: message, store: store)
          .opacity(hover || message.favourite || message.delivery == "failed" || message.delivery == "sending" ? 1 : 0.0)
      }
      .frame(maxWidth: message.fromBot ? .infinity : 620, alignment: message.fromBot ? .leading : .trailing)
      if message.fromBot { Spacer(minLength: 0) }
    }
    .onHover { hover = $0 }
    // Selecting text in this message: Comment… and Reply with Quote (SelectableText's menu).
    .environment(\.textActions, message.id > 0 ? TextActions(
      comment: { q in onComment(TextComment(chatId: chat.id, messageId: message.id, quote: q, text: "", messageDate: message.date, fromBot: message.fromBot)) },
      quote: { q in onQuote(message, q) }) : nil)
    .contextMenu {
      Button("Copy") {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(message.text, forType: .string)
      }
      Button("Reply", action: onReply)
      if message.id > 0 {
        Button("Forward…") { NotificationCenter.default.post(name: .suslikForward, object: message) }
        Divider()
        Button(message.favourite ? "Remove from Favourites" : "Add to Favourites") {
          Task { await store.setFavourite(message, !message.favourite) }
        }
      }
    }
  }
}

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
        Label(message.deliveryError?.error ?? "Not sent", systemImage: "exclamationmark.circle").foregroundStyle(.red)
        if let cid = message.clientId { Button("Resend") { store.retry(clientId: cid) }.buttonStyle(.link) }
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

struct ReplyHeader: View {
  let reply: ReplyTo
  let chat: Chat
  let store: Store
  var body: some View {
    let target = store.messages[chat.id]?.first { $0.id == reply.messageId }
    HStack(spacing: 6) {
      Rectangle().fill(Color.accentColor).frame(width: 3)
      VStack(alignment: .leading, spacing: 1) {
        Text(target?.fromBot == false ? "You" : "Суслик").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
        Text(reply.quote ?? Markdown.preview(target?.text ?? "…", limit: 90)).font(.caption).lineLimit(2).foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4).padding(.trailing, 8)
    .fixedSize(horizontal: false, vertical: true)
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

/// "Thinking…" with the bot's current steps (memory, notes, browsing), as in the Android app.
struct ThinkingView: View {
  let activity: Activity
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button { withAnimation(.snappy) { expanded.toggle() } } label: {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(activity.steps.last(where: { $0.status == "running" })?.label ?? "Thinking…").lineLimit(1)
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
  @FocusState private var focused: Bool
  @State private var editing: Bool?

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
        TextField(readOnly ? "This chat is read-only" : "Message", text: $text, axis: .vertical)
          .textFieldStyle(.plain)
          .lineLimit(1...10)
          .focused($focused)
          .disabled(readOnly)
          .onSubmit(sendIfReady)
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
    .padding(.horizontal, 14).padding(.vertical, 10)
    .glassEffect(.regular, in: .rect(cornerRadius: 22))
    .onAppear { focused = true }
  }

  private var canSend: Bool { !readOnly && (hasComments || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty) }

  private func sendIfReady() { if canSend { send() } }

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
          Text(comments.count == 1 ? "1 comment" : "\(comments.count) comments").fontWeight(.semibold)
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
