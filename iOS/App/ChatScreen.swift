import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.stream, chat.markdown, chat.outbox
// iOS only: the conversation itself. The Mac draws it with TGUIKit's AppKit table (its own row layouts and
// selection) and Android with Telegram X's; the iPhone's is SwiftUI over the same Store, Timeline and Markdown from
// SuslikKit, with the shared CardView, AvatarView and FileCache.
struct ChatScreen: View {
  @Bindable var store: Store
  let chatId: Int64
  @State private var text = ""
  @FocusState private var typing: Bool
  /// The first reply he had not read when the chat opened: "New Messages" above it, and the chat opens there
  /// (feature: chat.reading_position).
  @State private var firstUnread: Int64?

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
            MessageRow(message: e.message, chatId: chatId, store: store)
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
      .onChange(of: firstUnread) { _, id in if let id { proxy.scrollTo(id, anchor: .top) } }
      .onChange(of: store.isThinking(chatId)) { _, on in if on { withAnimation { proxy.scrollTo("end", anchor: .bottom) } } }
    }
    .safeAreaInset(edge: .bottom) { composer }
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
      ToolbarItem(placement: .topBarTrailing) {
        if let chat { AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 30) }
      }
    }
    .task(id: chatId) {
      text = store.drafts[chatId]?.text ?? ""
      let lastRead = chat?.lastReadId ?? 0
      let unread = (chat?.unreadCount ?? 0) > 0
      await store.open(chatId)
      if unread { firstUnread = Timeline.firstUnread(store.timeline(chatId), after: lastRead) }
    }
    .onDisappear {
      if store.visibleChatId == chatId { store.visibleChatId = nil }
      // feature: chat.drafts
      store.drafts.set(ChatDraft(text: text), for: chatId)
    }
  }

  private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && chat?.readOnly != true }

  private var composer: some View {
    HStack(alignment: .bottom, spacing: 8) {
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
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(.bar)
  }

  private func send() {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    text = ""
    store.drafts.remove(chatId)
    // The outbox keeps it until the server has it (offline too), idempotent per clientId.
    store.send(chatId: chatId, text: t)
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

  var body: some View {
    if message.fromBot {
      VStack(alignment: .leading, spacing: 8) {
        if !message.text.isEmpty { PhoneMarkdown(text: message.text) }
        if !message.attachments.isEmpty { AttachmentStrip(attachments: message.attachments) }
        if let card = message.card { CardView(card: card, chatId: chatId, store: store) }
        Text(Date(timeIntervalSince1970: message.date).formatted(date: .omitted, time: .shortened))
          .font(.caption2).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contextMenu { Button("Copy", systemImage: "doc.on.doc") { Platform.copy(CardView.plainText(message.text)) } }
    } else {
      HStack {
        Spacer(minLength: 48)
        VStack(alignment: .trailing, spacing: 4) {
          if !message.attachments.isEmpty { AttachmentStrip(attachments: message.attachments) }
          if !message.text.isEmpty {
            Text(Markdown.inline(message.text))
              .foregroundStyle(.white)
              .tint(.white)
              .padding(.horizontal, 12).padding(.vertical, 8)
              .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor))
              .textSelection(.enabled)
          }
          delivery
        }
      }
      .contextMenu { Button("Copy", systemImage: "doc.on.doc") { Platform.copy(CardView.plainText(message.text)) } }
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
        }
      }
    case "waiting"?:
      Label("Waiting for Suslik", systemImage: "hourglass").font(.caption2).foregroundStyle(.secondary)
    default:
      Text(Date(timeIntervalSince1970: message.date).formatted(date: .omitted, time: .shortened))
        .font(.caption2).foregroundStyle(.secondary)
    }
  }
}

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
      ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, b in block(b) }
    }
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

// iOS only: one picture in a message, whole (never cropped), from the shared FileCache.
struct PictureTile: View {
  let attachment: Attachment
  @Environment(\.backend) private var backend
  @State private var image: UIImage?

  private var ratio: CGFloat {
    attachment.width > 0 && attachment.height > 0 ? CGFloat(attachment.width) / CGFloat(attachment.height) : 4 / 3
  }

  var body: some View {
    Group {
      if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) }
      else { RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: .secondarySystemBackground)).aspectRatio(ratio, contentMode: .fit) }
    }
    .frame(maxWidth: 260)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .task(id: attachment.fileId) {
      guard let backend, let u = try? await FileCache.shared.url(fileId: attachment.fileId, name: attachment.name, backend: backend) else { return }
      image = UIImage(contentsOfFile: u.path)
    }
  }
}
