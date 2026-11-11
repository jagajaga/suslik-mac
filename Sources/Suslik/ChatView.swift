import SwiftUI
import UniformTypeIdentifiers
import SuslikKit

/// One chat: messages (bot replies full width, the owner's in green bubbles), the bot's thinking steps while it
/// works, and the composer (text, files by drag & drop / paste / the + button, reply bar).
struct ChatView: View {
  let store: Store
  let chat: Chat
  /// A message to bring into view and briefly highlight (from Favourites or Files).
  var focus: Int64?
  @Binding var inspector: InspectorTarget?
  @State private var chatFiles: FilesModel
  @State private var highlighted: Int64?
  @State private var draft = ""
  @State private var files: [URL] = []
  @State private var replyTo: Message?
  @State private var dropTargeted = false
  @State private var width: CGFloat = 0

  init(store: Store, chat: Chat, focus: Int64? = nil, inspector: Binding<InspectorTarget?>) {
    self.store = store; self.chat = chat; self.focus = focus; _inspector = inspector
    _chatFiles = State(initialValue: FilesModel(backend: store.backend, chatId: chat.id))
  }

  private var timeline: [Message] { store.timeline(chat.id) }

  /// The panel's width, and whether the chat still has a readable width beside it (else it floats over the chat).
  private static let panelWidth: CGFloat = 300
  private var panelBeside: Bool { width >= 400 + ChatView.panelWidth }

  var body: some View {
    HStack(spacing: 0) {
      conversation
      if inspector != nil && panelBeside {
        Divider()
        panel.frame(width: ChatView.panelWidth)
      }
    }
    .overlay(alignment: .trailing) {
      if inspector != nil && !panelBeside {
        panel
          .frame(width: min(ChatView.panelWidth + 20, max(240, width - 48)))
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
          .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
          .shadow(color: .black.opacity(0.2), radius: 18, y: 6)
          .padding([.top, .trailing], 10)
          .padding(.bottom, 78)  // the composer stays in reach below it
          .transition(.move(edge: .trailing).combined(with: .opacity))
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .animation(.snappy, value: inspector)
    .toolbar { toolbar }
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
    .onReceive(NotificationCenter.default.publisher(for: .suslikDemoSend)) { n in
      if let t = n.object as? String { draft = t; send() }
    }
    .onDisappear { if store.visibleChatId == chat.id { store.visibleChatId = nil } }
  }

  /// Files of this chat, a person, or a meeting; with a close button (also Esc).
  private var panel: some View {
    VStack(spacing: 0) {
      HStack {
        Spacer()
        Button { inspector = nil } label: { Image(systemName: "xmark").font(.callout.weight(.semibold)) }
          .buttonStyle(.borderless).foregroundStyle(.secondary).help("Close (Esc)")
          .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 12).padding(.top, 10)
      Group {
        switch inspector {
        case .person(let pid): PersonInspector(store: store, pid: pid)
        case .meeting(let id): MeetingInspector(store: store, id: id) { inspector = .person($0) }
        default: FilesBrowser(store: store, model: chatFiles, compact: true)
        }
      }
      .frame(maxHeight: .infinity, alignment: .top)
    }
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    if let meeting = chat.meetingIds.first {
      ToolbarItem {
        Button { inspector = inspector == .meeting(meeting) ? nil : .meeting(meeting) } label: {
          Label("Meeting", systemImage: "person.2.wave.2")
        }
        .help("The meeting this chat is about")
      }
    }
    ToolbarItem {
      Button { inspector = inspector == .files ? nil : .files } label: { Label("Files in This Chat", systemImage: "paperclip") }
        .help("Files in this chat")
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
            MessageRow(message: m, chat: chat, store: store, onReply: { replyTo = m })
              .padding(highlighted == m.id ? 6 : 0)
              .background(RoundedRectangle(cornerRadius: 14).fill(Color.suslikGreen.opacity(highlighted == m.id ? 0.12 : 0)))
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
      .defaultScrollAnchor(.bottom)
      .onChange(of: timeline.last?.text) { _, _ in if highlighted == nil { proxy.scrollTo("bottom", anchor: .bottom) } }
      .task(id: store.messages[chat.id]?.count ?? -1) {
        guard let focus, highlighted == nil, store.messages[chat.id]?.contains(where: { $0.id == focus }) == true else { return }
        highlighted = focus
        try? await Task.sleep(nanoseconds: 150_000_000)
        withAnimation { proxy.scrollTo(focus, anchor: .center) }
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        withAnimation(.easeOut(duration: 0.6)) { highlighted = -1 }
      }
      .onChange(of: store.activities[chat.id]?.steps.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
    }
    .safeAreaInset(edge: .bottom) {
      Composer(text: $draft, files: $files, replyTo: $replyTo, readOnly: chat.readOnly || chat.isTelegram, send: send,
               editLast: { store.takeBackLast(chat.id) })
        .padding(.horizontal, 20).padding(.bottom, 14)
        .frame(maxWidth: 900)
    }
    .overlay {
      if dropTargeted {
        RoundedRectangle(cornerRadius: 18).strokeBorder(Color.suslikGreen, style: StrokeStyle(lineWidth: 2, dash: [8]))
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
    let r = replyTo.map { ReplyTo(messageId: $0.id) }
    store.send(chatId: chat.id, text: draft, files: files, replyTo: r)
    draft = ""; files = []; replyTo = nil
  }
}

struct MessageRow: View {
  let message: Message
  let chat: Chat
  let store: Store
  let onReply: () -> Void
  @State private var hover = false

  var body: some View {
    HStack(alignment: .top) {
      if !message.fromBot { Spacer(minLength: 80) }
      VStack(alignment: message.fromBot ? .leading : .trailing, spacing: 6) {
        if let r = message.replyTo { ReplyHeader(reply: r, chat: chat, store: store) }
        if !message.attachments.isEmpty { AttachmentsView(attachments: message.attachments, store: store) }
        if message.fromBot {
          MarkdownView(text: message.text)
            .textSelection(.enabled)
          if message.streaming { StreamingCaret() }
          if let card = message.card, !message.streaming { CardView(card: card, chatId: chat.id, store: store).id(card.id + card.state) }
        } else if !message.text.isEmpty {
          Text(Markdown.inline(message.text))
            .textSelection(.enabled)
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.suslikGreen))
        }
        Meta(message: message, store: store)
          .opacity(hover || message.favourite || message.delivery == "failed" || message.delivery == "sending" ? 1 : 0.0)
      }
      .frame(maxWidth: message.fromBot ? .infinity : 620, alignment: message.fromBot ? .leading : .trailing)
      if message.fromBot { Spacer(minLength: 0) }
    }
    .onHover { hover = $0 }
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
      Rectangle().fill(Color.suslikGreen).frame(width: 3)
      VStack(alignment: .leading, spacing: 1) {
        Text(target?.fromBot == false ? "You" : "Суслик").font(.caption.weight(.semibold)).foregroundStyle(Color.suslikGreen)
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
    RoundedRectangle(cornerRadius: 1).fill(Color.suslikGreen).frame(width: 8, height: 14)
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
              .foregroundStyle(s.status == "done" ? Color.suslikGreen : .secondary)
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
  let send: () -> Void
  /// ↑ in the empty composer: the last message back for correcting.
  let editLast: () -> (text: String, takenBack: Bool)?
  @FocusState private var focused: Bool
  @State private var editing: Bool?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let r = replyTo {
        HStack {
          Image(systemName: "arrowshape.turn.up.left").foregroundStyle(Color.suslikGreen)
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
        TextField(readOnly ? "This Telegram chat is read-only here" : "Message", text: $text, axis: .vertical)
          .textFieldStyle(.plain)
          .lineLimit(1...10)
          .focused($focused)
          .disabled(readOnly)
          .onSubmit(sendIfReady)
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
            .background(Circle().fill(canSend ? Color.suslikGreen : Color.gray.opacity(0.4)))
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

  private var canSend: Bool { !readOnly && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty) }

  private func sendIfReady() { if canSend { send() } }

  private func pickFiles() {
    let p = NSOpenPanel()
    p.allowsMultipleSelection = true
    p.canChooseDirectories = false
    if p.runModal() == .OK { files.append(contentsOf: p.urls) }
  }
}
