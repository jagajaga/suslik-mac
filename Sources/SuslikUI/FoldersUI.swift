import SwiftUI
import SuslikKit

/// What the folder sheet is for: a new folder (with these chats in it), or renaming one.
public enum FolderSheetMode: Identifiable {
  case new(chatIds: [Int64])
  case edit(Folder, emojiFirst: Bool)
  /// New Folder… on a suggestion's decision bar: a folder with its chat, then Find Similar for it.
  case review(SuggestionItem, name: String, emoji: String)
  /// New Folder with These… on several selected suggestions: a folder with their chats, then Find Similar for it.
  case reviewBatch([SuggestionItem], emoji: String)

  /// New Folder… on a suggestion's decision bar: a new-folder suggestion's own name and emoji, else the chat's emoji.
  @MainActor public static func reviewing(_ item: SuggestionItem, store: Store) -> FolderSheetMode {
    if item.kind == .create { return .review(item, name: item.suggestion.title, emoji: item.suggestion.emoji.isEmpty ? "📁" : item.suggestion.emoji) }
    let e = item.chatId.flatMap { store.chat($0)?.avatar.emoji } ?? ""
    return .review(item, name: "", emoji: e.isEmpty ? "📁" : e)
  }

  public var id: String {
    switch self {
    case .new(let ids): "new-\(ids)"
    case .edit(let f, let e): "edit-\(f.id)-\(e)"
    case .review(let item, _, _): "review-\(item.id)"
    case .reviewBatch(let items, _): "review-batch-\(items.map(\.id))"
    }
  }
}

// feature: chats.folders.manage
/// New Folder / Rename Folder: a name and one emoji, as Reminders' New List sheet has a name and an icon. The Mac's
/// sidebar and Suggestions open it, and the iPhone's chat list and its Folders page.
public struct FolderSheet: View {
  let store: Store
  let mode: FolderSheetMode
  /// Called with the new folder once the server has it (to show it).
  var created: (Folder) -> Void = { _ in }

  public init(store: Store, mode: FolderSheetMode, created: @escaping (Folder) -> Void = { _ in }) {
    self.store = store; self.mode = mode; self.created = created
  }
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var emoji = ""
  @FocusState private var focus: Field?
  private enum Field { case name, emoji }

  static let quickEmoji = ["📁", "💼", "🏠", "✈️", "💰", "🧠", "📚", "🎓", "❤️", "🛒", "🗓️", "🎲", "🛠️", "📬", "🎬", "⚽️"]

  private var isNew: Bool { if case .edit = mode { false } else { true } }
  private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

  public var body: some View {
    #if os(iOS)
    // The iPhone: the title, Cancel and Create in the navigation bar, as its other sheets.
    NavigationStack {
      ScrollView { VStack(alignment: .leading, spacing: 16) { about; fields }.padding(20) }
        .navigationTitle(isNew ? String(localized: "New Folder") : String(localized: "Rename Folder"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
          ToolbarItem(placement: .confirmationAction) { Button(isNew ? "Create" : "Save", action: save).disabled(trimmed.isEmpty) }
        }
    }
    .presentationDetents([.medium, .large])
    .onAppear(perform: start)
    #else
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Text(isNew ? "New Folder" : "Rename Folder").font(.headline)
        about
      }
      fields
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(isNew ? "Create" : "Save", action: save)
          .buttonStyle(.glassProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(trimmed.isEmpty)
      }
    }
    .padding(20)
    .frame(width: 340)
    .onAppear(perform: start)
    #endif
  }

  /// What a folder made from a suggestion starts with, under the title.
  @ViewBuilder private var about: some View {
    if case .review(let item, _, _) = mode {
      Text(item.kind == .create ? "With the chats Суслик picked. It then looks for more chats like them."
                                : "With \u{201C}\(item.chatTitle)\u{201D}. Суслик then looks for similar chats to add.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    if case .reviewBatch(let items, _) = mode {
      Text("With the selected chats (\(SuggestionBatch(items).chatIds.count)). Суслик then looks for similar chats to add.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }

  /// The emoji and the name, and the emoji to pick from.
  @ViewBuilder private var fields: some View {
    HStack(spacing: 10) {
      TextField("", text: $emoji)
        .font(.title2)
        .multilineTextAlignment(.center)
        .frame(width: 46)
        .textFieldStyle(.roundedBorder)
        .focused($focus, equals: .emoji)
        .help("The folder's emoji")
        .onChange(of: emoji) { _, new in
          // One emoji: the last one typed or picked replaces the one before.
          let one = new.last.map(String.init) ?? ""
          if one != new { emoji = one }
        }
      TextField("Name", text: $name)
        .textFieldStyle(.roundedBorder)
        .focused($focus, equals: .name)
        .onSubmit(save)
    }
    VStack(alignment: .leading, spacing: 6) {
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 8), alignment: .leading, spacing: 4) {
        ForEach(Self.quickEmoji, id: \.self) { e in
          Button { emoji = e } label: {
            Text(e).font(.title3).frame(width: 30, height: 28)
              .background(RoundedRectangle(cornerRadius: 6).fill(emoji == e ? Color.accentColor.opacity(0.25) : .clear))
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Use \(e)")
        }
      }
      if Platform.hasEmojiPalette {
        Button("Emoji & Symbols…") {
          focus = .emoji
          Platform.showEmojiPalette()
        }
        .linkLike()
        .font(.callout)
      }
    }
  }

  private func start() {
    switch mode {
    case .new: name = ""; emoji = "📁"; focus = .name
    case .review(_, let n, let e): name = n; emoji = e; focus = .name
    case .reviewBatch(_, let e): name = ""; emoji = e; focus = .name
    case .edit(let f, let emojiFirst): name = f.title; emoji = f.emoji; focus = emojiFirst ? .emoji : .name
    }
  }

  private func save() {
    guard !trimmed.isEmpty else { return }
    let (t, e) = (trimmed, emoji)
    switch mode {
    case .new(let ids):
      Task { if let f = await store.createFolder(title: t, emoji: e, chatIds: ids) { created(f) } }
    case .edit(let f, _):
      Task { await store.updateFolder(f.id, title: t == f.title ? nil : t, emoji: e == f.emoji || e.isEmpty ? nil : e) }
    case .review(let item, _, _):
      Task { await store.newFolder(title: t, emoji: e, for: item) }
    case .reviewBatch(let items, _):
      Task { await store.newFolder(title: t, emoji: e, for: items) }
    }
    dismiss()
  }
}

// feature: chats.folders.suggestions
/// A pending suggestion about the folder on screen, above its chats (SuslikUI's SuggestionBanner, as Tidy up's): what it
/// proposes, the chats it is about, Accept and Dismiss.
public struct FolderSuggestionBanner: View {
  let store: Store
  let suggestion: FolderSuggestion

  public init(store: Store, suggestion: FolderSuggestion) { self.store = store; self.suggestion = suggestion }

  private var icon: String {
    switch suggestion.kind {
    case .create: "folder.badge.plus"
    case .add: "plus.rectangle.on.folder"
    case .merge: "arrow.triangle.merge"
    case .other: "sparkles"
    }
  }

  private var accept: String {
    switch suggestion.kind {
    case .create: String(localized: "Create")
    case .add: String(localized: "Add")
    case .merge: String(localized: "Merge")
    case .other: String(localized: "Accept")
    }
  }

  public var body: some View {
    SuggestionBanner(icon: icon, title: suggestion.text.isEmpty ? String(localized: "Suggestion") : suggestion.text,
                     detail: suggestion.chatTitles.joined(separator: ", ")) {
      Button(accept) { Task { await store.decide(suggestion, accept: true) } }
        .buttonStyle(.borderedProminent)
      Button("Dismiss") { Task { await store.decide(suggestion, accept: false) } }
        .buttonStyle(.bordered)
    }
  }
}

// feature: chats.folders.manage
/// A chat's place in the folders: "Folders" with a checkmark per folder (as Android's Folders… sheet), and
/// "Remove from …" when its list is that folder's.
public struct ChatFolderMenu: View {
  let store: Store
  let chat: Chat
  let folderId: Int64?

  public init(store: Store, chat: Chat, folderId: Int64?) { self.store = store; self.chat = chat; self.folderId = folderId }

  public var body: some View {
    Menu("Folders") {
      ForEach(store.folders) { f in
        Toggle(isOn: Binding(get: { f.chatIds.contains(chat.id) }, set: { _ in Task { await store.toggle(chat.id, in: f.id) } })) {
          Text("\(f.emoji) \(f.title)")
        }
      }
      if !store.folders.isEmpty { Divider() }
      Button("New Folder with This Chat…") { NotificationCenter.default.post(name: .suslikNewFolder, object: [chat.id]) }
    }
    if let folderId, let f = store.folders.first(where: { $0.id == folderId }), f.chatIds.contains(chat.id) {
      Button("Remove from \u{201C}\(f.title)\u{201D}") { Task { await store.remove(chat.id, from: f.id) } }
    }
  }
}

extension Chat {
  /// What a dragged chat carries: its suslik:// link (a folder row takes it; other apps get a link).
  public var dragURL: URL { URL(string: "suslik://chat/\(id)")! }
}

extension Notification.Name {
  /// Opens the New Folder sheet; the object is the chat ids to put in it ([Int64]) or nil.
  public static let suslikNewFolder = Notification.Name("suslik.newFolder")
}
