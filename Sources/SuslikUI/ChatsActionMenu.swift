import SwiftUI
import SuslikKit

// feature: chats.multiselect, chats.merge
// The actions on several chats as a menu: the Mac's list's context menu and the iPhone's Select mode show this one.

/// The context menu on several selected chats.
public struct ChatsActionButtons: View {
  let store: Store
  let selection: ChatSelection

  public init(store: Store, selection: ChatSelection) { self.store = store; self.selection = selection }

  public var body: some View {
    let merge = ChatsActionItem.merge(selection)
    Button(merge.title, systemImage: merge.icon) { post(.merge) }.disabled(!merge.enabled)
    Divider()
    let items = ChatsActionItem.all(selection)
    ForEach(items.prefix(3)) { item in Button(item.title, systemImage: item.icon) { post(item.kind) } }
    ChatsFolderMenu(store: store, ids: selection.ids)
    // feature: chats.auto_rename
    // Each chat named from its conversation (the Mac's Space on several chats).
    let rename = ChatsActionItem.autoRename(selection)
    Button(rename.title, systemImage: rename.icon) { post(.autoRename) }.disabled(!rename.enabled)
    Divider()
    ForEach(items.suffix(2)) { item in
      Button(item.title, systemImage: item.icon, role: item.destructive ? .destructive : nil) { post(item.kind) }
    }
  }

  private func post(_ kind: ChatsAction.Kind) { ChatsAction(ids: selection.ids, kind: kind).post() }
}

/// Add to Folder ▸ for several chats: every folder, and a new one made with them.
public struct ChatsFolderMenu: View {
  let store: Store
  let ids: [Int64]

  public init(store: Store, ids: [Int64]) { self.store = store; self.ids = ids }

  public var body: some View {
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

