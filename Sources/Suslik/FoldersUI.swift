import SwiftUI
import AppKit
import SuslikKit

/// What the folder sheet is for: a new folder (with these chats in it), or renaming one.
enum FolderSheetMode: Identifiable {
  case new(chatIds: [Int64])
  case edit(Folder, emojiFirst: Bool)

  var id: String {
    switch self {
    case .new(let ids): "new-\(ids)"
    case .edit(let f, let e): "edit-\(f.id)-\(e)"
    }
  }
}

// feature: chats.folders.manage
/// New Folder / Rename Folder: a name and one emoji, as Reminders' New List sheet has a name and an icon.
struct FolderSheet: View {
  let store: Store
  let mode: FolderSheetMode
  /// Called with the new folder once the server has it (to show it).
  var created: (Folder) -> Void = { _ in }
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var emoji = ""
  @FocusState private var focus: Field?
  private enum Field { case name, emoji }

  static let quickEmoji = ["📁", "💼", "🏠", "✈️", "💰", "🧠", "📚", "🎓", "❤️", "🛒", "🗓️", "🎲", "🛠️", "📬", "🎬", "⚽️"]

  private var isNew: Bool { if case .new = mode { true } else { false } }
  private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(isNew ? "New Folder" : "Rename Folder").font(.headline)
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
        Button("Emoji & Symbols…") {
          focus = .emoji
          DispatchQueue.main.async { NSApp.orderFrontCharacterPalette(nil) }
        }
        .buttonStyle(.link)
        .font(.callout)
      }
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
    .onAppear {
      switch mode {
      case .new: name = ""; emoji = "📁"; focus = .name
      case .edit(let f, let emojiFirst): name = f.title; emoji = f.emoji; focus = emojiFirst ? .emoji : .name
      }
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
    }
    dismiss()
  }
}

// feature: chats.folders.suggestions
/// One AI suggestion: what it proposes, the chats it is about, Accept and Dismiss.
struct SuggestionRow: View {
  let store: Store
  let suggestion: FolderSuggestion
  var compact = false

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

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 24)
      VStack(alignment: .leading, spacing: 6) {
        Text(suggestion.text.isEmpty ? "Suggestion" : suggestion.text).font(.headline).lineLimit(2)
        if !suggestion.chatTitles.isEmpty {
          Text(suggestion.chatTitles.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(compact ? 1 : 3)
        }
        HStack(spacing: 8) {
          Button(accept) { Task { await store.decide(suggestion, accept: true) } }
            .buttonStyle(.borderedProminent)
          Button("Dismiss") { Task { await store.decide(suggestion, accept: false) } }
            .buttonStyle(.bordered)
        }
        .controlSize(.small)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 6)
  }
}

/// The middle column for "Suggestions": every pending one, newest last, as the server lists them.
struct SuggestionsList: View {
  let store: Store

  var body: some View {
    List {
      ForEach(store.suggestions) { s in SuggestionRow(store: store, suggestion: s) }
    }
    .listStyle(.inset)
    .overlay {
      if store.suggestions.isEmpty {
        ContentUnavailableView("No Suggestions", systemImage: "sparkles",
                               description: Text("Суслик has nothing to ask about your folders right now."))
      }
    }
  }
}

/// The detail column for "Suggestions": how folders come about (the owner asked whether they are automatic).
struct SuggestionsExplainer: View {
  var body: some View {
    ContentUnavailableView {
      Label("Folders Sort Themselves", systemImage: "sparkles")
    } description: {
      Text("""
        Суслик puts your chats into folders as they change, and a chat can be in several. \
        When it is not sure, it asks here first.

        Your own changes always win: folders you make, rename or reorder, and chats you add \
        or take out stay as you left them.
        """)
    } actions: {
      Button("New Folder…") { NotificationCenter.default.post(name: .suslikNewFolder, object: nil) }
    }
  }
}

/// A pending suggestion about the folder on screen, above its chats (as Mail shows what it found above a mailbox).
struct FolderSuggestionBanner: View {
  let store: Store
  let suggestion: FolderSuggestion

  var body: some View {
    SuggestionRow(store: store, suggestion: suggestion, compact: true)
      .padding(.horizontal, 10).padding(.vertical, 4)
      .background(RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.08)))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.tint.opacity(0.25)))
  }
}

// feature: chats.folders.manage
/// A chat's place in the folders: "Folders" with a checkmark per folder (as Android's Folders… sheet), and
/// "Remove from …" when its list is that folder's.
struct ChatFolderMenu: View {
  let store: Store
  let chat: Chat
  let folderId: Int64?

  var body: some View {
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
  var dragURL: URL { URL(string: "suslik://chat/\(id)")! }
}

extension Notification.Name {
  /// Opens the New Folder sheet; the object is the chat ids to put in it ([Int64]) or nil.
  static let suslikNewFolder = Notification.Name("suslik.newFolder")
}
