import SwiftUI
import SuslikKit

// feature: chats.list
public struct ChatRow: View {
  public let chat: Chat
  public let typing: Bool
  public var thinking: Bool = false
  /// The bot runs a task in the background for this chat (feature: chat.background_work).
  public var background: Bool = false
  /// What he has typed here and not sent (shown as Mail shows a draft, in red).
  public var draft: ChatDraft? = nil
  /// A combine is still making this chat: "summarising…" instead of its first message (feature: chats.folders.tidy.background).
  public var combining: String? = nil
  /// A change made offline waits for the server (a quiet clock before the time). feature: offline.cache
  public var pending: Bool = false
  /// Why the organiser archived it (the Archive list), under its last message. feature: chats.folders.suggestions
  public var reason: String? = nil

  private var unread: Bool { chat.unreadCount > 0 || chat.markedUnread }

  public var body: some View {
    HStack(spacing: 6) {
      // Unread as in Mail and Messages: a dot before the row (grey when muted), not a count bubble.
      Circle().fill(unread ? (chat.muted ? Color.secondary : Color.accentColor) : Color.clear)
        .frame(width: 8, height: 8)
        .accessibilityLabel(unread ? String(localized: "Unread") : "")
      AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 40)
        .padding(.trailing, 4)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text(chat.displayTitle).font(.headline.weight(unread ? .bold : .semibold)).lineLimit(1)
          // feature: chats.telegram
          if chat.isTelegram {
            Image(systemName: "paperplane.fill").font(.caption2).foregroundStyle(.secondary)
              .help("A Telegram chat").accessibilityLabel("Telegram")
          }
          if chat.muted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary) }
          if chat.pinned {
            Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).help("Pinned").accessibilityLabel("Pinned")
          }
          Spacer(minLength: 4)
          if pending { PendingMark() }
          Text(Dates.short(chat.updatedAt)).font(.caption).foregroundStyle(.secondary)
        }
        HStack(alignment: .top) {
          Group {
            if thinking { Text("thinking…").foregroundStyle(Color.accentColor) }
            else if typing { Text("typing…").foregroundStyle(Color.accentColor) }
            else if let combining { Text(combining).foregroundStyle(Color.accentColor) }
            else if background { Text("working in background…").foregroundStyle(Color.accentColor) }
            else if let draft { Text("Draft: ").foregroundStyle(.red) + Text(draft.preview).foregroundStyle(.secondary) }
            else { previewText.foregroundStyle(.secondary) }
          }
          .font(.subheadline).lineLimit(reason == nil ? 2 : 1)
          Spacer(minLength: 0)
        }
        if let reason {
          Label(reason, systemImage: "archivebox").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            .labelStyle(.titleAndIcon).help(reason)
        }
      }
    }
    .padding(.vertical, 4)
  }

  /// The last message: "You: " for his own, a photo or file symbol before one with attachments.
  private var previewText: Text {
    guard let m = chat.lastMessage else { return Text("") }
    var t = Text(m.fromBot ? "" : "You: ")
    if let a = m.attachments.first {
      let photos = m.attachments.allSatisfy(\.isImage)
      t = t + Text(Image(systemName: photos ? "photo" : "doc")) + Text(" ")
      if m.text.isEmpty {
        let n = m.attachments.count
        return t + Text(photos ? String(localized: "\(n) photos") : (n == 1 ? a.name : String(localized: "\(n) files")))
      }
    }
    return t + Text(Markdown.preview(m.text))
  }

  public init(chat: Chat, typing: Bool, thinking: Bool = false, background: Bool = false, draft: ChatDraft? = nil, combining: String? = nil,
              pending: Bool = false, reason: String? = nil) {
    self.chat = chat
    self.reason = reason
    self.typing = typing
    self.thinking = thinking
    self.background = background
    self.draft = draft
    self.combining = combining
    self.pending = pending
  }
}
