import SwiftUI
import SuslikKit
import SuslikUI

// feature: chats.multiselect
// Several chats selected in the list (⌘-click, ⇧-click, ⌘A), acted on together as Mail acts on several messages:
// the list's context menu, the detail column ("3 chats selected" and its buttons), the Chat menu and ⌫.

extension FocusedValues {
  /// The chats selected together in the list, when there are two or more (the Chat menu then acts on them all).
  @Entry var chosenChats: [Chat]?
}

extension Store {
  /// The chats the middle column lists in [place], in its order.
  func chatsListed(in place: Place) -> [Chat] { place == .archive ? archived : chats(inFolder: place.folderId) }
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
        case .archive, .unarchive:
          // Out of this list (unless it lists both): the selection moves on to the next chat.
          if (place == .archive) != (a.kind == .archive) { moveOn(from: ids) }
          Task { await a.perform(on: store) }
        case .delete: deleting = ids
        case .merge:
          Task {
            if let c = await a.perform(on: store) { place = .all; chosen = [c.id]; selection = c.id }
          }
        case .newFolder: NotificationCenter.default.post(name: .suslikNewFolder, object: ids)
        default: Task { await a.perform(on: store) }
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
