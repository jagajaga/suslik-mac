import AppKit
import SwiftUI
import SuslikKit

/// Suslik ▸ Settings… (⌘,): the account and the app's shortcuts, as a standard macOS settings window.
struct SettingsView: View {
  @Bindable var model: AppModel

  var body: some View {
    TabView {
      Tab("Account", systemImage: "person.crop.circle") { AccountSettings(model: model) }
      Tab("General", systemImage: "gearshape") { GeneralSettings() }
    }
    .frame(width: 460)
    .scenePadding()
  }
}

private struct AccountSettings: View {
  @Bindable var model: AppModel
  @State private var confirming = false

  var body: some View {
    Form {
      if let store = model.store {
        LabeledContent("Signed in as", value: store.session.ownerName.isEmpty ? "—" : store.session.ownerName)
        LabeledContent("Assistant", value: store.session.botName.isEmpty ? "—" : store.session.botName)
        LabeledContent("Server", value: store.session.server)
        LabeledContent("Status") {
          Text(!store.live ? "Connecting…" : store.botConnected ? "Connected" : "Assistant offline")
            .foregroundStyle(!store.live || !store.botConnected ? .secondary : .primary)
        }
        Section {
          HStack {
            Spacer()
            Button("Sign Out…", role: .destructive) { confirming = true }
          }
        }
      } else {
        Text("Not signed in.").foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .confirmationDialog("Sign out of Suslik on this Mac?", isPresented: $confirming) {
      Button("Sign Out", role: .destructive) { model.signOut() }
    } message: {
      Text("You sign in again with your password and authenticator code.")
    }
  }
}

private struct GeneralSettings: View {
  @State private var quickAsk = HotKey.enabled
  var body: some View {
    Form {
      Toggle("Ask Суслик from anywhere", isOn: Binding(get: { quickAsk }, set: { quickAsk = $0; HotKey.enabled = $0 }))
      LabeledContent("Shortcut") { ShortcutRecorder() }
        .disabled(!quickAsk)
      LabeledContent("New chat", value: "⌘ N")
      LabeledContent("Search chats", value: "⌘ K")
      Section {
        HStack {
          Text("Notifications")
          Spacer()
          Button("Open Notification Settings…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
          }
        }
      }
    }
    .formStyle(.grouped)
  }
}
