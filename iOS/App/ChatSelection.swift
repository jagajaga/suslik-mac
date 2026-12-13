import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.message_actions
// iOS only: a message in the iPhone's Select mode (the Mac picks in its AppKit list, with ⌘-click and ⇧-click): the
// shared round mark before it, and a tap anywhere on it picks or unpicks it (its own buttons and menu wait).
struct PickableMessage: ViewModifier {
  let id: Int64
  @Binding var picked: Set<Int64>?

  func body(content: Content) -> some View {
    if let p = picked, id > 0 {
      HStack(alignment: .center, spacing: 10) {
        SelectionMark(on: p.contains(id))
        content.allowsHitTesting(false)
      }
      .contentShape(Rectangle())
      .onTapGesture {
        guard var s = picked else { return }
        if s.contains(id) { s.remove(id) } else { s.insert(id) }
        picked = s
      }
      .accessibilityAddTraits(.isButton)
    } else {
      content
    }
  }
}

extension View {
  /// The message [id] in the chat's Select mode, while [picked] is set (feature: chat.message_actions).
  func pickable(_ id: Int64, picked: Binding<Set<Int64>?>) -> some View {
    modifier(PickableMessage(id: id, picked: picked))
  }
}

// feature: chat.message_actions
// iOS only: the shared SelectionBar in place of the iPhone's message box, over the picked messages of this chat: Copy,
// Forward, Favourites, Share, Delete (the Mac's chat puts the same bar under its AppKit list, without Favourites).
struct PickedMessagesBar: View {
  let store: Store
  let chatId: Int64
  @Binding var picked: Set<Int64>?
  /// The chats to forward them to (the chat's own sheet).
  let forward: ([Message]) -> Void
  /// Delete… asked once for all of them (the chat's own question).
  let delete: ([Int64]) -> Void

  private var pickedMessages: [Message] {
    let ids = picked ?? []
    return store.timeline(chatId).filter { ids.contains($0.id) }
  }

  var body: some View {
    let list = pickedMessages
    let allFavourite = !list.isEmpty && list.allSatisfy(\.favourite)
    SelectionBar(count: list.count, text: Store.copyText(list),
                 copy: { Platform.copy(Store.copyText(list)); picked = nil },
                 forward: { forward(list); picked = nil },
                 favourite: { favourite(list, !allFavourite) },
                 allFavourite: allFavourite,
                 delete: { delete(list.map(\.id)) },
                 done: { picked = nil })
      .padding(.horizontal, 12).padding(.vertical, 8)
      // Deleted (or gone from the chat): nothing left to act on, so Select mode ends.
      .onChange(of: list.count) { old, new in if new == 0 && old > 0 { picked = nil } }
  }

  /// All of them into Favourites, or all out when every one is in already (each sent as the message's own star is).
  private func favourite(_ list: [Message], _ on: Bool) {
    let store = store
    for m in list where m.favourite != on { Task { await store.setFavourite(m, on) } }
  }
}
