import SwiftUI
import SuslikKit
import SuslikUI

// feature: chats.multiselect
// Several chats selected in the list (⌘-click, ⇧-click, ⌘A), acted on together as Mail acts on several messages:
// the list's context menu, the detail column ("3 chats selected" and its buttons), the Chat menu and ⌫.

/// An action on the chats selected together. Delete asks first (ChatSelectionHandler).
struct ChatsAction {
  enum Kind: Equatable { case read, unread, pin, unpin, mute, unmute, archive, unarchive, delete, merge, folder(Int64), newFolder, autoRename }
  let ids: [Int64]
  let kind: Kind

  @MainActor func post() { NotificationCenter.default.post(name: .suslikChatsAction, object: self) }
}

extension Notification.Name {
  /// A ChatsAction.
  static let suslikChatsAction = Notification.Name("suslik.chatsAction")
}

extension FocusedValues {
  /// The chats selected together in the list, when there are two or more (the Chat menu then acts on them all).
  @Entry var chosenChats: [Chat]?
}

extension Store {
  /// The chats the middle column lists in [place], in its order.
  func chatsListed(in place: Place) -> [Chat] { place == .archive ? archived : chats(inFolder: place.folderId) }
}

/// One action on a selection, as both the context menu and the detail column's buttons show it.
struct ChatsActionItem: Identifiable {
  let kind: ChatsAction.Kind
  let title: String
  let icon: String
  var destructive = false
  var enabled = true
  var help: String?
  var id: String { title }

  /// Mail's rule for a mixed selection: Pin pins them all unless every one is pinned already, and so on.
  static func all(_ sel: ChatSelection) -> [ChatsActionItem] {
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

  // feature: chats.merge
  static func merge(_ sel: ChatSelection) -> ChatsActionItem {
    ChatsActionItem(kind: .merge, title: String(localized: "New Chat About These"), icon: "bubble.left.and.text.bubble.right",
                    enabled: sel.canMerge, help: sel.canMerge ? String(localized: "A new chat that has read these chats")
                      : String(localized: "Pick 2 to 10 chats to start a chat about them"))
  }
}

/// The context menu on several selected chats.
struct ChatsActionButtons: View {
  let store: Store
  let selection: ChatSelection

  var body: some View {
    let merge = ChatsActionItem.merge(selection)
    Button(merge.title, systemImage: merge.icon) { post(.merge) }.disabled(!merge.enabled)
    Divider()
    let items = ChatsActionItem.all(selection)
    ForEach(items.prefix(3)) { item in Button(item.title, systemImage: item.icon) { post(item.kind) } }
    ChatsFolderMenu(store: store, ids: selection.ids)
    Divider()
    ForEach(items.suffix(2)) { item in
      Button(item.title, systemImage: item.icon, role: item.destructive ? .destructive : nil) { post(item.kind) }
    }
  }

  private func post(_ kind: ChatsAction.Kind) { ChatsAction(ids: selection.ids, kind: kind).post() }
}

/// Add to Folder ▸ for several chats: every folder, and a new one made with them.
struct ChatsFolderMenu: View {
  let store: Store
  let ids: [Int64]

  var body: some View {
    Menu {
      let folders = store.folders.filter { $0.id > 0 }
      ForEach(folders) { f in
        // A checkmark when every selected chat is in it already (as Finder's Tags on several files).
        let all = ids.allSatisfy { f.chatIds.contains($0) }
        Button { ChatsAction(ids: ids, kind: .folder(f.id)).post() } label: {
          if all { Label("\(f.emoji) \(f.title)", systemImage: "checkmark") } else { Text("\(f.emoji) \(f.title)") }
        }
        .disabled(all)
      }
      if !folders.isEmpty { Divider() }
      Button("New Folder with These Chats…") { ChatsAction(ids: ids, kind: .newFolder).post() }
    } label: {
      Label("Add to Folder", systemImage: "folder.badge.plus")
    }
  }
}

/// Add to Folder among the detail column's buttons: a button as wide as its neighbours, its symbol and words set as
/// theirs, that opens the folders as a menu. (SwiftUI's Menu as a button keeps a narrower size of its own in the grid
/// and sets the symbol against the words: Looks run 43949826956, 34-chats-selected.)
struct ChatsFolderButton: View {
  let store: Store
  let ids: [Int64]

  var body: some View {
    Button { menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) } label: {
      HStack(spacing: 6) {
        Label("Add to Folder", systemImage: "folder.badge.plus")
        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered).controlSize(.large)
  }

  /// The same items as ChatsFolderMenu: every folder (checked and dimmed when all the chats are in it), then a new one.
  private func menu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let folders = store.folders.filter { $0.id > 0 }
    for f in folders {
      let all = ids.allSatisfy { f.chatIds.contains($0) }
      let item = ClosureMenuItem("\(f.emoji) \(f.title)") { ChatsAction(ids: ids, kind: .folder(f.id)).post() }
      item.state = all ? .on : .off
      item.isEnabled = !all
      menu.addItem(item)
    }
    if !folders.isEmpty { menu.addItem(.separator()) }
    menu.addItem(ClosureMenuItem(String(localized: "New Folder with These Chats…")) { ChatsAction(ids: ids, kind: .newFolder).post() })
    return menu
  }
}

/// The detail column while several chats are selected: how many, which, and what can be done with them.
struct ChatsSelectedView: View {
  let store: Store
  let selection: ChatSelection

  var body: some View {
    SelectionSummary(title: String(localized: "\(selection.count) Chats Selected"), lines: selection.chats.map(\.displayTitle)) {
      ForEach(selection.chats.prefix(5)) { c in AvatarView(avatar: c.avatar, title: c.displayTitle, size: 54).selectionStackIcon() }
    } actions: {
      let merge = ChatsActionItem.merge(selection)
      VStack(spacing: 6) {
        Button { post(.merge) } label: { Label(merge.title, systemImage: merge.icon) }
          .buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(!merge.enabled)
        Text(merge.help ?? "").font(.caption).foregroundStyle(.secondary)
      }
      .padding(.top, 4)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 210), spacing: 8)], spacing: 8) {
        let items = ChatsActionItem.all(selection)
        ForEach(items.prefix(3)) { item in button(item) }
        ChatsFolderButton(store: store, ids: selection.ids)
        ForEach(items.suffix(2)) { item in button(item) }
      }
      .frame(maxWidth: 660)
    }
    .navigationTitle(String(localized: "\(selection.count) Chats Selected"))
  }

  private func button(_ item: ChatsActionItem) -> some View {
    Button(role: item.destructive ? .destructive : nil) { post(item.kind) } label: {
      Label(item.title, systemImage: item.icon).frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered).controlSize(.large)
  }

  private func post(_ kind: ChatsAction.Kind) { ChatsAction(ids: selection.ids, kind: kind).post() }
}

/// Carries out ChatsActions: optimistic changes in the Store, Delete after one confirmation naming the count, and the
/// selection moved on (as in Mail) when the chats leave the list.
struct ChatSelectionHandler: ViewModifier {
  let store: Store
  @Binding var chosen: Set<Int64>
  @Binding var selection: Int64?
  @Binding var place: Place
  @State private var deleting: [Int64]?

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .suslikChatsAction)) { n in
        guard let a = n.object as? ChatsAction, !a.ids.isEmpty else { return }
        let ids = a.ids
        switch a.kind {
        case .read: Task { await store.setUnread(ids, false) }
        case .unread: Task { await store.setUnread(ids, true) }
        case .pin: Task { await store.setPinned(ids, true) }
        case .unpin: Task { await store.setPinned(ids, false) }
        case .mute: Task { await store.setMuted(ids, true) }
        case .unmute: Task { await store.setMuted(ids, false) }
        case .archive, .unarchive:
          // Out of this list (unless it lists both): the selection moves on to the next chat.
          let on = a.kind == .archive
          if (place == .archive) != on { moveOn(from: ids) }
          Task { await store.setArchived(ids, on) }
        case .delete: deleting = ids
        case .merge:
          Task {
            if let c = await store.merge(ids) { place = .all; chosen = [c.id]; selection = c.id }
          }
        case .folder(let f): Task { await store.add(ids, to: f) }
        case .newFolder: NotificationCenter.default.post(name: .suslikNewFolder, object: ids)
        case .autoRename: Task { await store.autoRename(ids) }
        }
      }
      .confirmationDialog(deleting.map { String(localized: "Delete \($0.count) chats?") } ?? "",
                          isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { ids in
        Button(String(localized: "Delete \(ids.count) Chats"), role: .destructive) {
          moveOn(from: ids)
          Task { await store.deleteChats(ids) }
        }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("The chats and their messages are deleted on all your devices. This cannot be undone.")
      }
      .onReceive(NotificationCenter.default.publisher(for: .suslikShow)) { n in if n.object as? String == "dismiss" { deleting = nil } }
  }

  private func moveOn(from ids: [Int64]) {
    let next = ChatSelection.next(after: Set(ids), in: store.chatsListed(in: place).map(\.id))
    chosen = next.map { [$0] } ?? []
    selection = next
  }
}
