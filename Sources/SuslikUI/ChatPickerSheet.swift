import SwiftUI
import SuslikKit

// feature: chat.forward
/// Pick chats: where to forward a message, or which chats a new "chat about these" should know.
public struct ChatPickerSheet: View {
  let store: Store
  let title: String
  let subtitle: String?
  let action: String
  var minimum = 1
  var maximum = 10
  var initial: Set<Int64> = []
  var excluded: Set<Int64> = []
  /// A "New Chat" row first (forwarding): picking it makes a chat and sends there.
  var newChat: (() -> Void)?
  let done: ([Int64]) -> Void

  public init(store: Store, title: String, subtitle: String?, action: String, minimum: Int = 1, maximum: Int = 10,
              initial: Set<Int64> = [], excluded: Set<Int64> = [], newChat: (() -> Void)? = nil, done: @escaping ([Int64]) -> Void) {
    self.store = store; self.title = title; self.subtitle = subtitle; self.action = action
    self.minimum = minimum; self.maximum = maximum; self.initial = initial; self.excluded = excluded
    self.newChat = newChat; self.done = done
  }
  @Environment(\.dismiss) private var dismiss
  @State private var selected: Set<Int64> = []
  @State private var search = ""

  private var chats: [Chat] {
    let q = search.trimmingCharacters(in: .whitespaces).lowercased()
    return store.chats.filter { !excluded.contains($0.id) && !$0.readOnly && (q.isEmpty || $0.displayTitle.lowercased().contains(q)) }
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.title3.weight(.semibold))
        if let subtitle { Text(subtitle).foregroundStyle(.secondary).lineLimit(2) }
      }
      TextField("Search chats", text: $search).textFieldStyle(.roundedBorder)
      List {
        if let newChat {
          Button { newChat(); dismiss() } label: {
            HStack(spacing: 10) {
              Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Color.accentColor)
              Image(systemName: "square.and.pencil").frame(width: 28, height: 28).foregroundStyle(.secondary)
              Text("New Chat").lineLimit(1)
              Spacer()
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        ForEach(chats) { c in row(c) }
      }
      .listStyle(.inset)
      .clipShape(RoundedRectangle(cornerRadius: 10))
      HStack {
        Text(selected.isEmpty ? (minimum > 1 ? String(localized: "Pick \(minimum) or more") : String(localized: "Pick a chat")) : String(localized: "\(selected.count) selected"))
          .foregroundStyle(.secondary)
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(action) { done(store.chats.map(\.id).filter(selected.contains)); dismiss() }
          .buttonStyle(.glassProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(selected.count < minimum)
      }
    }
    .padding(20)
    #if os(macOS)
    .frame(width: 440, height: 520)
    #else
    .presentationDetents([.large])
    #endif
    .onAppear { selected = initial }
  }

  private func row(_ c: Chat) -> some View {
        Button { toggle(c.id) } label: {
          HStack(spacing: 10) {
            Image(systemName: selected.contains(c.id) ? "checkmark.circle.fill" : "circle")
              .font(.title3).foregroundStyle(selected.contains(c.id) ? Color.accentColor : .secondary)
            AvatarView(avatar: c.avatar, title: c.displayTitle, size: 28)
            Text(c.displayTitle).lineLimit(1)
            Spacer()
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!selected.contains(c.id) && selected.count >= maximum)
  }

  private func toggle(_ id: Int64) {
    if selected.contains(id) { selected.remove(id) } else if selected.count < maximum { selected.insert(id) }
  }
}
