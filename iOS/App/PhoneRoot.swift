import SwiftUI
import SuslikKit
import SuslikUI

/// The iPhone's places, one tab each.
enum PhoneTab: String, Hashable { case chats, memory, settings }

// iOS only: the iPhone's top level is a tab bar (the Mac's is a sidebar in one window, Android's a drawer).
struct PhoneRoot: View {
  let model: PhoneModel
  @Bindable var store: Store
  @State private var tab: PhoneTab
  @State private var chatPath: [Int64]
  @State private var settingsPath: [SettingsPage]

  init(model: PhoneModel, store: Store) {
    self.model = model
    self.store = store
    let screen = PhoneLaunch.current.screen
    _tab = State(initialValue: screen == "memory" ? .memory : (screen == "settings" || screen == "connections") ? .settings : .chats)
    _chatPath = State(initialValue: [])
    _settingsPath = State(initialValue: screen == "connections" ? [.connections] : [])
  }

  var body: some View {
    TabView(selection: $tab) {
      Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: PhoneTab.chats) {
        NavigationStack(path: $chatPath) {
          ChatsScreen(store: store, path: $chatPath)
            .navigationDestination(for: Int64.self) { id in ChatScreen(store: store, chatId: id) }
        }
      }
      .badge(store.unreadChats.count)
      Tab("Memory", systemImage: "brain", value: PhoneTab.memory) {
        NavigationStack {
          MemoryScreen(store: store) { settingsPath = [.connections]; tab = .settings }
        }
      }
      Tab("Settings", systemImage: "gearshape", value: PhoneTab.settings) {
        NavigationStack(path: $settingsPath) { SettingsScreen(model: model, store: store, path: $settingsPath) }
      }
    }
    .task {
      // The captures open a chat straight away (the demo's first).
      if PhoneLaunch.current.screen == "chat" {
        for _ in 0..<50 where store.chats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        if let first = store.chats.first { chatPath = [first.id] }
      }
    }
  }
}
