// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import SuslikKit

// feature: connect.extensions
/// Opened from the same Connections row on both platforms.
struct AIAccountSettings: View {
  @State private var model: AIAccountModel
  @State private var confirm: AIAccount?
  @State private var editing = false
  @State private var circle = AIAccount.Circle()
  @State private var action: Task<Void, Never>?
  let close: () -> Void
  private let isDemo: Bool

  init(backend: SectionsBackend, close: @escaping () -> Void) {
    _model = State(initialValue: AIAccountModel(backend: backend))
    self.close = close
    self.isDemo = backend is DemoBackend
  }

  var body: some View {
    NavigationStack {
      Form {
        if let message = model.error {
          Section {
            Text(message)
            Button("Refresh") { perform { await model.open() } }
          }
        }
        if model.working || (model.status == nil && model.error == nil) {
          progress
        } else if let status = model.status {
          accounts(status)
        }
      }
      .formStyle(.grouped)
      .navigationTitle("AI account")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) } }
      .navigationDestination(isPresented: $editing) {
        if let status = model.status {
          AIAccountRules(circle: $circle, status: status, saving: model.working, error: model.error) {
            perform {
              await model.save(circle)
              if model.error == nil { editing = false }
            }
          }
        }
      }
      .alert("Use \(confirm?.title ?? "") everywhere?", isPresented: Binding(
        get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { mode in
        Button("Switch account") { perform { await model.use(mode) } }
        Button("Cancel", role: .cancel) {}
      } message: { mode in
        if mode.billed { Text("All model usage will be billed to this API key.") }
        else { Text("All model usage will count toward your subscription limits.") }
      }
    }
    #if os(macOS)
    .frame(width: 480, height: 560)
    #endif
    .task {
      guard model.status == nil else { return }
      await model.open()
      if isDemo, ProcessInfo.processInfo.arguments.contains("connections-ext-ai-circle"), let rule = model.status?.circle {
        circle = rule
        circle.order = [.claude, .codex]
        editing = true
      }
    }
    .onDisappear { action?.cancel() }
  }

  private func perform(_ work: @escaping @MainActor () async -> Void) {
    guard !model.working else { return }
    action = Task { await work() }
  }

  @ViewBuilder private var progress: some View {
    if let code = model.code {
      Section("Connect Codex") {
        Text("Enter this code on the OpenAI sign-in page.")
        Text(code).font(.title.monospaced()).textSelection(.enabled).privacySensitive()
        Link("Open OpenAI", destination: URL(string: "https://auth.openai.com/codex/device")!)
        ProgressView("Waiting for approval…")
      }
    } else if model.connecting {
      ProgressView("Connecting Codex…")
    } else {
      ProgressView("Checking your account…")
    }
  }

  @ViewBuilder private func accounts(_ status: AIAccount.Status) -> some View {
    if status.result == "connected" && status.selected != .codex {
      Text("Codex connected. Choose it below to switch.")
    }
    Section {
      ForEach(AIAccount.allCases, id: \.self) { mode in
        let available = status.ready.contains(mode)
        let active = status.selected == mode
        let row = HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text(mode.title).foregroundStyle(.primary)
            if !available {
              if mode == .codex { Text("Connect ChatGPT subscription").font(.subheadline).foregroundStyle(Color.accentColor) }
              else if mode.billed { Text("Add a key in Secrets").font(.subheadline).foregroundStyle(.secondary) }
              else { Text("Connect on your server").font(.subheadline).foregroundStyle(.secondary) }
            } else if !mode.billed {
              Text(mode == .claude ? "Claude subscription" : "ChatGPT subscription")
                .font(.subheadline).foregroundStyle(.secondary)
            }
          }
          Spacer()
          if active { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityLabel("Active") }
        }
        .frame(minHeight: 44).contentShape(Rectangle())
        if active || (!available && mode != .codex) {
          row
        } else {
          Button {
            if available { confirm = mode }
            else { perform { await model.connect() } }
          } label: { row }
          .buttonStyle(.plain)
        }
      }
    } header: {
      Text("Choose one account for all tasks")
    } footer: {
      if status.selected != nil { Text("Applies to chats, agents, scheduled tasks and memory.") }
      else if let chat = status.chat { Text("Chats use \(chat.title). Background tasks still have separate settings.") }
      else { Text("Choose an account for chats, agents, scheduled tasks and memory.") }
    }
    if let rule = status.circle {
      Section {
        Button {
          circle = rule
          if circle.order.isEmpty, let active = status.selected { circle.add(active) }
          editing = true
        } label: {
          HStack {
            Label("Switch circle", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(Color.accentColor)
            Spacer()
            if !rule.enabled { Text("Off").foregroundStyle(.secondary) }
            else if let active = status.selected, rule.order.contains(active) { Text("On").foregroundStyle(.secondary) }
            else { Text("Paused").foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
          }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
      } footer: {
        Text("Set the account order and when to switch automatically.")
      }
    }
  }
}

private struct AIAccountRules: View {
  @Binding var circle: AIAccount.Circle
  let status: AIAccount.Status
  let saving: Bool
  let error: String?
  let save: () -> Void

  var body: some View {
    let issue = circle.issue(selected: status.selected, ready: status.ready)
    let available = status.ready.filter { !circle.order.contains($0) }
    Form {
      Section { Toggle("Switch automatically", isOn: $circle.enabled) }
      Section {
        ForEach(circle.order, id: \.self) { mode in
          if let index = circle.order.firstIndex(of: mode) {
            HStack(spacing: 8) {
              Text(String(index + 1)).foregroundStyle(.secondary).monospacedDigit()
              VStack(alignment: .leading) {
                Text(mode.title)
                if status.selected == mode { Text("Active").font(.caption).foregroundStyle(Color.accentColor) }
                if !status.ready.contains(mode) { Text("Unavailable").font(.caption).foregroundStyle(.secondary) }
              }
              Spacer(minLength: 0)
              if index > 0 {
                Button { circle.order.swapAt(index, index - 1) } label: {
                  Image(systemName: "arrow.up").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Move \(mode.title) up")
              }
              Button {
                circle.order.removeAll { $0 == mode }
                if !circle.order.contains(where: \.billed) { circle.paid = false }
              } label: {
                Image(systemName: "minus").frame(width: 44, height: 44).contentShape(Rectangle())
              }.accessibilityLabel("Remove \(mode.title)")
            }.buttonStyle(.borderless)
          }
        }
        if !available.isEmpty {
          Menu {
            ForEach(available, id: \.self) { mode in
              Button(mode.title) { circle.add(mode) }
            }
          } label: { Label("Add account", systemImage: "plus") }
        }
      } header: {
        Text("Account order")
      } footer: {
        Text("After the last account, Suslik starts again at the first. Unavailable accounts are skipped.")
      }
      Section {
        Toggle("Usage limit reached", isOn: $circle.limits)
        Toggle("Service unavailable", isOn: $circle.outages)
        if circle.order.contains(where: \.billed) { Toggle("Allow automatic API charges", isOn: $circle.paid) }
      } header: {
        Text("Switch when")
      } footer: {
        if let issue, circle.enabled { Text(issue) }
        else { Text("One circle for chats, agents and memory.") }
      }
      Section {
        if let error { Text(error) }
        if saving { ProgressView("Saving…") }
        else { Button("Save circle", action: save).disabled(circle.enabled && issue != nil) }
      }
    }
    .formStyle(.grouped).disabled(saving).navigationTitle("Switch circle")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }
}
