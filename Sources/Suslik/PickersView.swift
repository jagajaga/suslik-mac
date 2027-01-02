import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.favourites, chats.sync.pins_favourites
/// Starred messages, newest star first; picking one opens its chat at that message.
struct FavouritesList: View {
  let store: Store
  @Binding var selection: String?
  @State private var search = ""
  @FocusState private var searchFocused: Bool

  private var visible: [Favourite] {
    let q = search.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return store.favourites }
    return store.favourites.filter { f in
      Markdown.words(f.message.text).localizedCaseInsensitiveContains(q) || f.chatTitle.localizedCaseInsensitiveContains(q)
        || f.message.attachments.contains { $0.name.localizedCaseInsensitiveContains(q) }
    }
  }

  var body: some View {
    List(selection: $selection) {
      ForEach(visible) { f in
        FavouriteRow(favourite: f, chat: store.chat(f.chatId))
          .tag(f.id)
          .contextMenu {
            Button("Remove from Favourites") { Task { await store.setFavourite(f.message, false) } }
            Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Markdown.words(f.message.text), forType: .string) }
          }
      }
    }
    .listStyle(.sidebar)
    .overlay {
      if store.favourites.isEmpty {
        ContentUnavailableView("No favourites", systemImage: "star", description: Text("Right-click a message and choose Add to Favourites."))
      } else if visible.isEmpty {
        ContentUnavailableView.search(text: search)
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search Favourites")
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
    .task {
      await store.loadFavourites()
      if selection == nil { selection = store.favourites.first?.id }  // like Mail: the newest one is open
    }
  }
}
