import SwiftUI
import SuslikKit

// feature: setup.local_mac

/// Settings ▸ This Mac: a tab of its own, shown when Suslik is installed on this Mac, so "Open Settings" in the setup
/// window lands on all of it with nothing to scroll.
struct LocalMacSettingsPage: View {
  @Bindable var lifecycle: LocalLifecycle
  let setup: LocalSetup
  var model: AppModel?

  /// The page's height, measured at its real width (LocalLifecycleTests.settingsPagesFitTheirContent): the content
  /// ends at 268 pt when running and 308 pt when stopped with a two-line problem.
  static let height: CGFloat = 350

  var body: some View {
    Form { LocalMacSettingsSection(lifecycle: lifecycle, setup: setup, model: model) }
  }
}

/// "Suslik on This Mac": its state, Start / Stop, the stay-on choices and Remove.
struct LocalMacSettingsSection: View {
  @Bindable var lifecycle: LocalLifecycle
  let setup: LocalSetup
  /// Signed out of the removed server when it is the one this Mac is signed in to; nil in tests that never remove.
  var model: AppModel?
  @State private var confirmRemove = false
  @State private var removeError: String?

  /// What the state line says.
  var status: String { lifecycle.statusText }

  var body: some View {
    Section {
      LabeledContent("Status") {
        HStack(spacing: 8) {
          if lifecycle.busy != nil { ProgressView().controlSize(.small) }
          Text(status).textSelection(.enabled).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
        }
      }
      if lifecycle.vmState == .running {
        Button("Stop Suslik") { Task { await lifecycle.stop() } }.disabled(lifecycle.busy != nil)
      } else {
        Button("Start Suslik") { Task { await lifecycle.start() } }.disabled(lifecycle.busy != nil)
      }
      LocalStayOnToggles(lifecycle: lifecycle)
      Button("Remove Suslik from This Mac…", role: .destructive) { confirmRemove = true }
        .disabled(lifecycle.busy != nil)
    } header: {
      Text("Suslik on This Mac")
    } footer: {
      Text(SetupText.stayOn()).font(.caption).foregroundStyle(.secondary)
    }
    .task { await lifecycle.refresh() }
    .confirmationDialog("Remove Suslik from This Mac?", isPresented: $confirmRemove) {
      Button("Remove Suslik from This Mac", role: .destructive) {
        Task {
          do {
            let gone = try await setup.remove()
            lifecycle.removed(); model?.signOut(ifOn: gone)
          } catch { removeError = error.localizedDescription }
        }
      }
    } message: {
      Text("This deletes this Mac's Suslik and everything in it: chats, notes, the graph. Devices signed in to it stop working.")
    }
    .alert("Suslik could not be removed", isPresented: Binding(get: { removeError != nil }, set: { if !$0 { removeError = nil } })) {
      Button("OK") {}
    } message: { Text(removeError ?? "") }
  }
}
