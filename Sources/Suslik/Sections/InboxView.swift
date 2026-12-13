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

struct InboxRow: View {
  let item: InboxItem
  /// Read or dismissed offline, waiting for the server (feature: offline.cache).
  var pending = false

  var body: some View {
    HStack(alignment: .top, spacing: 6) {
      Circle().fill(item.read ? Color.clear : Color.accentColor).frame(width: 8, height: 8).padding(.top, 14)
        .accessibilityLabel(item.read ? "" : "Unread")
      Badge(text: item.emoji, color: item.high ? "#E5574F" : "#5B8DEF", size: 36, emoji: true).padding(.trailing, 4)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline) {
          Text(item.title).font(.headline.weight(item.read ? .semibold : .bold)).lineLimit(1)
          Spacer(minLength: 4)
          if pending { PendingMark() }
          Text(Dates.short(item.createdAt)).font(.caption).foregroundStyle(.secondary)
        }
        if !item.preview.isEmpty {
          Text(item.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
      }
    }
    .padding(.vertical, 4)
  }
}

/// One notification: the whole text, its buttons, Open (its link or its chat), and Reply.
struct InboxDetail: View {
  let sections: Sections
  let item: InboxItem
  @State private var reply = ""
  @State private var busy = false

  private func when(full: Bool) -> some View {
    Text(When.dateTime(Date(timeIntervalSince1970: item.createdAt), full: full)).lineLimit(1)
  }

  @ViewBuilder private func important(dot: Bool) -> some View {
    if item.high {
      if dot { Text("·") }
      Label("Important", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red).lineLimit(1)
    }
  }

  var body: some View {
    DetailScroll {
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .top, spacing: 14) {
          Badge(text: item.emoji, color: item.high ? "#E5574F" : "#5B8DEF", size: 52, emoji: true)
          VStack(alignment: .leading, spacing: 4) {
            Text(item.title).font(.title2.weight(.semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            // The whole date where it fits on one line, a shorter one where not, and "Important" under it last: wrapped,
            // the date took two lines and left the dot alone between them (Looks run 43967703110, 25-inbox at 900,
            // English and Russian).
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 6) { when(full: true); important(dot: true) }
              HStack(spacing: 6) { when(full: false); important(dot: true) }
              VStack(alignment: .leading, spacing: 2) { when(full: false); important(dot: false) }
            }
            .font(.callout).foregroundStyle(.secondary)
          }
        }
        if !item.body.isEmpty { MarkdownView(text: item.body) }
        // feature: inbox.open
        // On a second row where they do not fit side by side: never cut ("Open Me…", "Remind in 10…" at 900 wide,
        // Looks run 43961059552, 25-inbox).
        FlowRow(spacing: 8) {
          Button { Task { busy = true; await sections.open(item); busy = false } } label: { Label(openTitle, systemImage: openIcon) }
            .buttonStyle(.borderedProminent)
          ForEach(item.actions) { a in
            Button(a.label) { Task { busy = true; await sections.act(item, a); busy = false } }
          }
          if busy { ProgressView().controlSize(.small) }
        }
        .disabled(busy)
        .controlSize(.large)
        Divider()
        // feature: inbox.reply
        VStack(alignment: .leading, spacing: 6) {
          Text("Reply").font(.headline)
          HStack(alignment: .bottom, spacing: 8) {
            TextField("Write to Суслик about this…", text: $reply, axis: .vertical)
              .textFieldStyle(.roundedBorder).lineLimit(1...5)
              .onSubmit(send)
            Button("Send", action: send).disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
              .keyboardShortcut(.return, modifiers: .command)
          }
          Text("Your reply opens a chat about this with Суслик.").font(.caption).foregroundStyle(.secondary)
        }
      }
      .padding(28)
      .frame(maxWidth: 760, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .suslikLinks()
    .navigationTitle(item.title)
    .task(id: item.id) { sections.markRead(item.id) }
  }

  private func send() {
    let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    Task {
      busy = true
      if await sections.reply(item, text: text) { reply = "" }
      busy = false
    }
  }

  private var openTitle: String {
    guard let t = item.target, let url = URL(string: t) else { return String(localized: "Open Chat") }
    switch SuslikLink(url) {
    case .meeting: return String(localized: "Open Meeting")
    case .person: return String(localized: "Open Person")
    case .note: return String(localized: "Open Note")
    case .workspace: return String(localized: "Open Document")
    case .chat: return String(localized: "Open Chat")
    case .skill: return String(localized: "Open Skill")
    default: return url.scheme?.hasPrefix("http") == true ? String(localized: "Open Link") : String(localized: "Open")
    }
  }

  private var openIcon: String {
    guard let t = item.target, let url = URL(string: t) else { return "bubble.left.and.bubble.right" }
    switch SuslikLink(url) {
    case .meeting: return "waveform"
    case .person: return "person.crop.circle"
    case .note: return "note.text"
    case .workspace: return "doc.text"
    default: return url.scheme?.hasPrefix("http") == true ? "safari" : "arrow.up.forward.square"
    }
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
        Badge(text: item.emoji, color: item.high ? "#E5574F" : "#5B8DEF", size: 54, emoji: true).selectionStackIcon(in: Badge.tile(54))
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
