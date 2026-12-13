import SwiftUI
import SuslikKit
import SuslikUI

// feature: inbox
/// The bot's notifications, newest first, as Mail lists messages: an unread dot, the title, two lines of the body,
/// the time. Swipe or ⌫ dismisses; selecting one reads it. ⌘-click, ⇧-click and ⌘A select several, to read or dismiss
/// together (feature: inbox.multiselect).
struct InboxList: View {
  @Bindable var sections: Sections
  @State private var search = ""
  @FocusState private var searchFocused: Bool

  private var visible: [InboxItem] { sections.inbox.filter { $0.matches(search) } }

  var body: some View {
    List(selection: $sections.inboxChosen) {
      ForEach(visible) { item in
        InboxRow(item: item, pending: sections.store.actions.pendingInbox.contains(item.id)).tag(item.id)
          .swipeActions(edge: .trailing) {
            Button(role: .destructive) { sections.dismiss([item.id]) } label: { Label("Dismiss", systemImage: "xmark") }
          }
          .swipeActions(edge: .leading) {
            if !item.read { Button { sections.markRead(item.id) } label: { Label("Read", systemImage: "envelope.open") }.tint(.accentColor) }
          }
      }
    }
    .listStyle(.sidebar)
    // Finder's rule: a right-click on a selected row acts on the whole selection, on another row on that row alone.
    .contextMenu(forSelectionType: String.self) { ids in
      let picked = sections.inbox.filter { ids.contains($0.id) }
      if picked.count == 1, let item = picked.first {
        Button("Open") { Task { await sections.open(item) } }
        if !item.read { Button("Mark as Read") { sections.markRead(item.id) } }
        Divider()
        Button("Dismiss") { sections.dismiss([item.id]) }
      } else if picked.count > 1 {
        Button("Mark as Read") { Task { await sections.markRead(ids) } }.disabled(picked.allSatisfy(\.read))
        Divider()
        Button("Dismiss \(picked.count) Notifications") { sections.dismiss(ids) }
      }
      if !ids.isEmpty {
        Divider()
        Button("Mark All as Read") { Task { await sections.markAllRead() } }.disabled(sections.inboxUnread == 0)
      }
    }
    .onDeleteCommand { if !sections.inboxChosen.isEmpty { sections.dismiss(sections.inboxChosen) } }
    .onChange(of: sections.inboxChosen) { old, new in
      // The detail column follows the one clicked last (⌘-click adds one), or the first still selected.
      let added = new.subtracting(old)
      if new.isEmpty { sections.inboxSelection = nil }
      else if added.count == 1 { sections.inboxSelection = added.first }
      else if sections.inboxSelection.map({ !new.contains($0) }) ?? true {
        sections.inboxSelection = visible.first { new.contains($0.id) }?.id ?? new.first
      }
    }
    .onChange(of: sections.inboxSelection, initial: true) { _, id in
      // Picked elsewhere (a notification banner, a link): that one alone.
      if let id { if !sections.inboxChosen.contains(id) { sections.inboxChosen = [id] } } else if !sections.inboxChosen.isEmpty { sections.inboxChosen = [] }
    }
    // Mail's Mailbox ▸ Mark All Messages as Read, at the foot of the list as Notes keeps New Folder there.
    .safeAreaInset(edge: .bottom, spacing: 0) {
      HStack {
        Button { Task { await sections.markAllRead() } } label: { Label("Mark All as Read", systemImage: "envelope.open") }
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .disabled(sections.inboxUnread == 0)
          .help("Mark every notification in the Inbox as read")
        Spacer()
      }
      .padding(.horizontal, 14).padding(.vertical, 10)
    }
    .overlay {
      if visible.isEmpty {
        if sections.inboxFresh.problem != nil, sections.inbox.isEmpty {
          LoadProblemView(freshness: sections.inboxFresh, title: "Can't load the inbox", icon: "tray")
        } else {
          ContentUnavailableView(search.isEmpty ? "Nothing new" : "Nothing found", systemImage: search.isEmpty ? "tray" : "magnifyingglass",
                                 description: Text(search.isEmpty ? "Reminders, briefs and alerts from Суслик show up here." : ""))
        }
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search Inbox")
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
    .task { await sections.loadInbox() }
  }
}

/// One notification beside the list: the shared page (SuslikUI's InboxItemPage, as the iPhone shows it), its text in
/// the Mac's Markdown reader.
struct InboxDetail: View {
  let sections: Sections
  let item: InboxItem

  var body: some View {
    DetailScroll {
      InboxItemPage(item: item, open: { await sections.open(item) }, act: { await sections.act(item, $0) },
                    reply: { await sections.reply(item, text: $0) }) {
        MarkdownView(text: item.body)
      }
      .padding(28)
      .frame(maxWidth: 760, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .suslikLinks()
    .navigationTitle(item.title)
    .task(id: item.id) { sections.markRead(item.id) }
  }
}

/// Several notifications selected: which, and Mark as Read / Dismiss for them all (feature: inbox.multiselect).
struct InboxSelection: View {
  let sections: Sections
  let ids: Set<String>

  var body: some View {
    let picked = sections.inbox.filter { ids.contains($0.id) }
    SelectionSummary(title: String(localized: "\(picked.count) Notifications Selected"), lines: picked.map(\.title)) {
      ForEach(picked.prefix(5)) { item in
        Badge(text: item.emoji, color: InboxLook.color(item), size: 54, emoji: true).selectionStackIcon(in: Badge.tile(54))
      }
    } actions: {
      HStack(spacing: 10) {
        Button { Task { await sections.markRead(ids) } } label: { Label("Mark as Read", systemImage: "envelope.open") }
          .buttonStyle(.borderedProminent)
          .disabled(picked.allSatisfy(\.read))
        Button(role: .destructive) { sections.dismiss(ids) } label: { Label("Dismiss", systemImage: "xmark") }
          .buttonStyle(.bordered)
      }
      .controlSize(.large)
      .padding(.top, 4)
    }
    .navigationTitle(String(localized: "\(picked.count) Notifications Selected"))
  }
}
