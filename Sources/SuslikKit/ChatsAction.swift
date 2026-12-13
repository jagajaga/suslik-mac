import Foundation

// Several chats acted on together: the Mac's selection in its list (ChatSelectionUI) and the iPhone's Select mode in its
// chat list, with the same actions, words and rules.

/// An action on the chats selected together. Delete asks first (ChatSelectionHandler).
public struct ChatsAction: Sendable {
  public enum Kind: Equatable, Sendable { case read, unread, pin, unpin, mute, unmute, archive, unarchive, delete, merge, folder(Int64), newFolder, autoRename }
  public let ids: [Int64]
  public let kind: Kind

  public init(ids: [Int64], kind: Kind) { self.ids = ids; self.kind = kind }

  @MainActor public func post() { NotificationCenter.default.post(name: .suslikChatsAction, object: self) }
}

extension Notification.Name {
  /// A ChatsAction.
  public static let suslikChatsAction = Notification.Name("suslik.chatsAction")
}

/// One action on a selection, as both the context menu and the detail column's buttons show it.
public struct ChatsActionItem: Identifiable, Sendable {
  public let kind: ChatsAction.Kind
  public let title: String
  public let icon: String
  public var destructive = false
  public var enabled = true
  public var help: String?
  public var id: String { title }

  /// Mail's rule for a mixed selection: Pin pins them all unless every one is pinned already, and so on.
  public static func all(_ sel: ChatSelection) -> [ChatsActionItem] {
    [
      ChatsActionItem(kind: sel.anyUnread ? .read : .unread, title: sel.anyUnread ? String(localized: "Mark as Read") : String(localized: "Mark as Unread"),
                      icon: sel.anyUnread ? "envelope.open" : "envelope.badge"),
      ChatsActionItem(kind: sel.allPinned ? .unpin : .pin, title: sel.allPinned ? String(localized: "Unpin") : String(localized: "Pin"),
                      icon: sel.allPinned ? "pin.slash" : "pin"),
      ChatsActionItem(kind: sel.allMuted ? .unmute : .mute, title: sel.allMuted ? String(localized: "Unmute") : String(localized: "Mute"),
                      icon: sel.allMuted ? "bell" : "bell.slash"),
      ChatsActionItem(kind: sel.allArchived ? .unarchive : .archive,
                      title: sel.allArchived ? String(localized: "Move to All Chats") : String(localized: "Archive"),
                      icon: sel.allArchived ? "tray.and.arrow.up" : "archivebox"),
      ChatsActionItem(kind: .delete, title: String(localized: "Delete \(sel.count) Chats…"), icon: "trash", destructive: true),
    ]
  }

  /// Let Suslik Name Them (chats.auto_rename, the Mac's Space with several chats selected): two chats or more, each named
  /// from its own conversation.
  public static func autoRename(_ sel: ChatSelection) -> ChatsActionItem {
    ChatsActionItem(kind: .autoRename, title: String(localized: "Let Suslik Name Them"), icon: "wand.and.stars", enabled: sel.count > 1,
                    help: String(localized: "Suslik names each chat from its conversation"))
  }

  /// New Chat About These (chats.merge): 2 to 10 chats.
  public static func merge(_ sel: ChatSelection) -> ChatsActionItem {
    ChatsActionItem(kind: .merge, title: String(localized: "New Chat About These"), icon: "bubble.left.and.text.bubble.right",
                    enabled: sel.canMerge, help: sel.canMerge ? String(localized: "A new chat that has read these chats")
                      : String(localized: "Pick 2 to 10 chats to start a chat about them"))
  }
}

extension ChatsAction {
  /// Does it, as both apps do: optimistic changes in the Store. Delete and New Folder are the caller's (a confirmation,
  /// a sheet); New Chat About These answers with the new chat to open.
  @MainActor @discardableResult
  public func perform(on store: Store) async -> Chat? {
    switch kind {
    case .read: await store.setUnread(ids, false)
    case .unread: await store.setUnread(ids, true)
    case .pin: await store.setPinned(ids, true)
    case .unpin: await store.setPinned(ids, false)
    case .mute: await store.setMuted(ids, true)
    case .unmute: await store.setMuted(ids, false)
    case .archive: await store.setArchived(ids, true)
    case .unarchive: await store.setArchived(ids, false)
    // New Chat About These (chats.merge).
    case .merge: return await store.merge(ids)
    case .folder(let f): await store.add(ids, to: f)
    case .autoRename: await store.autoRename(ids)
    case .delete: await store.deleteChats(ids)
    case .newFolder: break
    }
    return nil
  }
}
