import SwiftUI
import SuslikKit

// feature: agents
struct AgentTaskDraft {
  static let limit = 4000
  private(set) var original: String
  var text: String
  var latest: String?

  init(_ goal: String) {
    original = goal
    text = goal
  }

  var goal: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  var tooLong: Bool { goal.unicodeScalars.count > Self.limit }
  var canSave: Bool { latest == nil && !goal.isEmpty && !tooLong && goal != original && text != original }

  mutating func reviewLatest(keepEdits: Bool) {
    guard let latest else { return }
    original = latest
    if !keepEdits { text = latest }
    self.latest = nil
  }
}

struct AgentTaskEditor: View {
  let title: String
  let reload: () async throws -> String
  let save: (String, String) async throws -> Void
  @State private var draft: AgentTaskDraft
  @State private var saving = false
  @State private var problem: String?
  @State private var discard = false
  @FocusState private var focused: Bool
  @Environment(\.dismiss) private var dismiss

  init(title: String, goal: String, reload: @escaping () async throws -> String,
       save: @escaping (String, String) async throws -> Void) {
    self.title = title
    self.reload = reload
    self.save = save
    _draft = State(initialValue: AgentTaskDraft(goal))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button("Cancel", role: .cancel) {
          if draft.text == draft.original { dismiss() } else { discard = true }
        }
        .keyboardShortcut(.cancelAction)
        Spacer()
        Text("Edit task").font(.headline)
        Spacer()
        Button("Save", action: submit)
          .buttonStyle(.borderedProminent)
          .keyboardShortcut("s", modifiers: .command)
          .disabled(!draft.canSave)
      }
      Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
      if let latest = draft.latest {
        Text("The task changed elsewhere. Review the latest version below.").font(.callout.weight(.medium))
        ScrollView {
          Text(latest).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .frame(maxHeight: 140)
        HStack {
          Button("Use latest") { draft.reviewLatest(keepEdits: false) }
          Spacer()
          Button("Keep my edits") { draft.reviewLatest(keepEdits: true) }
        }.buttonStyle(.bordered)
      }
      TextEditor(text: $draft.text)
        .focused($focused)
        .font(.body)
        .scrollContentBackground(.hidden)
        .padding(8)
        .background(.background, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.35)) }
        .accessibilityLabel("Task instructions")
      if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
      HStack {
        if saving { ProgressView("Saving…") }
        else if draft.tooLong { Text("Shorten the task to save.").foregroundStyle(.red) }
        else if draft.goal.isEmpty { Text("Enter a task to save.") }
        else { Text("Changes apply to future runs.") }
        Spacer()
        Text("\(draft.goal.unicodeScalars.count) / \(AgentTaskDraft.limit)").monospacedDigit()
      }.font(.caption).foregroundStyle(.secondary)
    }
    .padding(16)
    #if os(macOS)
    .frame(minWidth: 450, idealWidth: 560, minHeight: 420, idealHeight: 500)
    #endif
    .disabled(saving)
    .interactiveDismissDisabled(saving || draft.text != draft.original)
    .alert("Discard changes?", isPresented: $discard) {
      Button("Keep editing", role: .cancel) {}
      Button("Discard", role: .destructive) { dismiss() }
    }
  }

  private func submit() {
    guard draft.canSave, !saving else { return }
    focused = false
    saving = true
    problem = nil
    Task {
      defer { saving = false }
      do {
        try await save(draft.goal, draft.original)
      } catch {
        if (error as? GatewayError)?.status == 409,
           let latest = try? await reload(), latest != draft.original {
          draft.latest = latest
        } else {
          problem = PlainReason.of(error)
        }
      }
    }
  }
}
