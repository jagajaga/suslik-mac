import SwiftUI
import SuslikKit
import SuslikUI

// feature: chats.folders.shortcuts
// iOS only: the iPhone switches folders from a strip of tabs over its chat list (Android's folder strip over its pages);
// the Mac has its folder column and ⌘1 to ⌘9.
struct FolderStrip: View {
  let folders: [Folder]
  @Binding var folderId: Int64?

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          tab(nil, String(localized: "All Chats"))
          ForEach(folders) { f in tab(f.id, "\(f.emoji) \(f.title)") }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
      }
      // The folder on screen in view (one picked from the title's menu may be far along the strip).
      .onChange(of: folderId, initial: true) { _, id in
        withAnimation { proxy.scrollTo(Self.tabId(id), anchor: .center) }
      }
    }
  }

  static func tabId(_ id: Int64?) -> String { id.map { "folder-\($0)" } ?? "folder-all" }

  @ViewBuilder private func tab(_ id: Int64?, _ title: String) -> some View {
    if folderId == id {
      Button { folderId = id } label: { Text(title).lineLimit(1) }
        .buttonStyle(.borderedProminent)
        .accessibilityAddTraits(.isSelected)
        .id(Self.tabId(id))
    } else {
      Button { folderId = id } label: { Text(title).lineLimit(1) }
        .buttonStyle(.bordered)
        .tint(Color.primary)
        .id(Self.tabId(id))
    }
  }
}

/// The captures of the chat list's own parts (`-screen chats-resort`, `chats-resort-done`, `chats-select-pins`): Re-sort
/// Chats with AI still sorting (the demo's sort held) or done, and two pinned chats with their handles in Select mode.
@MainActor enum ChatListPhoneCaptures {
  static func run(_ store: Store) async {
    guard let screen = PhoneLaunch.current.screen, ["chats-resort", "chats-resort-done", "chats-select-pins"].contains(screen) else { return }
    for _ in 0..<50 where store.chats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
    switch screen {
    case "chats-resort":
      await (store.backend as? DemoBackend)?.holdFoldersRebuild(true)
      Task { await store.rebuildFolders() }
    case "chats-resort-done":
      Task { await store.rebuildFolders() }
    default:
      await store.setPinned(104, true)
    }
  }
}
