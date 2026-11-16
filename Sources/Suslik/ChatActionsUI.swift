import SwiftUI
import AppKit
import SuslikKit

/// A chat action from a menu (the list's context menu, the Chat menu). Rename and Delete ask first, in RootView.
struct ChatAction {
  enum Kind { case rename, pin, mute, unread, archive, delete }
  let chatId: Int64
  let kind: Kind

  @MainActor func post() { NotificationCenter.default.post(name: .suslikChatAction, object: self) }
}

extension Notification.Name {
  /// A ChatAction.
  static let suslikChatAction = Notification.Name("suslik.chatAction")
  /// ⌘F in the chat (object: an optional query, for the demo captures).
  static let suslikFind = Notification.Name("suslik.find")
  /// Find Next (-1, an earlier match) / Find Previous (+1, a later one): an Int.
  static let suslikFindStep = Notification.Name("suslik.findStep")
  /// "Select Messages" in the chat (object: optional [Int64] to select, for the demo captures).
  static let suslikSelect = Notification.Name("suslik.select")
}

extension FocusedValues {
  /// The chat in the detail column (the Chat menu acts on it).
  @Entry var shownChat: Chat?
}

// feature: chats.actions
/// The actions on a chat, as Mail and Messages offer them on a conversation.
struct ChatActionButtons: View {
  let chat: Chat

  private var unread: Bool { chat.unreadCount > 0 || chat.markedUnread }

  var body: some View {
    Button(unread ? "Mark as Read" : "Mark as Unread", systemImage: unread ? "envelope.open" : "envelope.badge") {
      ChatAction(chatId: chat.id, kind: .unread).post()
    }
    Button(chat.pinned ? "Unpin" : "Pin", systemImage: chat.pinned ? "pin.slash" : "pin") { ChatAction(chatId: chat.id, kind: .pin).post() }
    Button(chat.muted ? "Unmute" : "Mute", systemImage: chat.muted ? "bell" : "bell.slash") { ChatAction(chatId: chat.id, kind: .mute).post() }
    Button("Rename…", systemImage: "pencil") { ChatAction(chatId: chat.id, kind: .rename).post() }
    Divider()
    Button(chat.archived ? "Move to All Chats" : "Archive", systemImage: chat.archived ? "tray.and.arrow.up" : "archivebox") {
      ChatAction(chatId: chat.id, kind: .archive).post()
    }
    Button("Delete Chat…", systemImage: "trash", role: .destructive) { ChatAction(chatId: chat.id, kind: .delete).post() }
  }
}

/// The menu bar's Chat menu, for the chat on screen, with Mail's shortcuts.
struct ChatCommands: Commands {
  @FocusedValue(\.shownChat) private var chat
  /// Two or more chats selected in the list: the menu acts on them all (feature: chats.multiselect).
  @FocusedValue(\.chosenChats) private var several

  var body: some Commands {
    CommandMenu("Chat") {
      if let several {
        let items = ChatsActionItem.all(ChatSelection(several))
        let merge = ChatsActionItem.merge(ChatSelection(several))
        Button(merge.title) { batch(merge.kind) }.disabled(!merge.enabled)
        Divider()
        Button(items[0].title) { batch(items[0].kind) }
          .keyboardShortcut("u", modifiers: [.command, .shift])
        Button(items[1].title) { batch(items[1].kind) }
        Button(items[2].title) { batch(items[2].kind) }
        Divider()
        Button(items[3].title) { batch(items[3].kind) }
          .keyboardShortcut("a", modifiers: [.command, .control])
        Button(items[4].title) {
          if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.isEditable { tv.deleteToBeginningOfLine(nil); return }
          batch(.delete)
        }
        .keyboardShortcut(.delete, modifiers: .command)
      } else {
      Group {
      let unread = (chat?.unreadCount ?? 0) > 0 || chat?.markedUnread == true
      Button(unread ? "Mark as Read" : "Mark as Unread") { act(.unread) }
        .keyboardShortcut("u", modifiers: [.command, .shift])
      Button(chat?.pinned == true ? "Unpin" : "Pin") { act(.pin) }
      Button(chat?.muted == true ? "Unmute" : "Mute") { act(.mute) }
      Button("Rename…") { act(.rename) }
      Divider()
      Button(chat?.archived == true ? "Move to All Chats" : "Archive") { act(.archive) }
        .keyboardShortcut("a", modifiers: [.command, .control])
      Button("Delete Chat…") {
        // ⌘⌫ while typing deletes to the start of the line, as everywhere on the Mac.
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.isEditable { tv.deleteToBeginningOfLine(nil); return }
        act(.delete)
      }
      .keyboardShortcut(.delete, modifiers: .command)
      Divider()
      Button("Select Messages") { NotificationCenter.default.post(name: .suslikSelect, object: nil) }
        .keyboardShortcut("l", modifiers: [.command, .shift])
      }
      .disabled(chat == nil)
      }
      Divider()
      ChatToolButtons(chat: chat)
    }
    CommandGroup(replacing: .textEditing) {
      Menu("Find") {
        Button("Find in Chat…") { NotificationCenter.default.post(name: .suslikFind, object: nil) }
          .keyboardShortcut("f")
        // From the newest match up the chat, as Messages searches.
        Button("Find Next") { NotificationCenter.default.post(name: .suslikFindStep, object: -1) }
          .keyboardShortcut("g")
        Button("Find Previous") { NotificationCenter.default.post(name: .suslikFindStep, object: 1) }
          .keyboardShortcut("g", modifiers: [.command, .shift])
        Divider()
        Button("Search All Chats") { NotificationCenter.default.post(name: .suslikSearch, object: nil) }
          .keyboardShortcut("f", modifiers: [.command, .option])
      }
    }
  }

  private func batch(_ kind: ChatsAction.Kind) {
    if let several { ChatsAction(ids: several.map(\.id), kind: kind).post() }
  }

  private func act(_ kind: ChatAction.Kind) {
    if let chat { ChatAction(chatId: chat.id, kind: kind).post() }
  }
}

/// A message found by the sidebar's search: its chat, when, and the words around the match.
struct MessageHitRow: View {
  let message: Message
  let chat: Chat?
  let query: String

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      AvatarView(avatar: chat?.avatar ?? Avatar(), title: chat?.displayTitle ?? "", size: 24)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text(chat?.displayTitle ?? "Chat").font(.subheadline.weight(.semibold)).lineLimit(1)
          Spacer(minLength: 4)
          Text(Dates.short(message.date)).font(.caption).foregroundStyle(.secondary)
        }
        Text(highlighted).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
      }
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }

  private var highlighted: AttributedString {
    let snippet = (message.fromBot ? "" : "You: ") + Search.snippet(message.text, query: query)
    var a = AttributedString(snippet)
    if let r = a.range(of: query.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive]) {
      a[r].foregroundColor = .primary
      a[r].inlinePresentationIntent = .stronglyEmphasized
    }
    return a
  }
}
