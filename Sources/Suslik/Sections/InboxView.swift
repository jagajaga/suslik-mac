import SwiftUI
import SuslikKit

// feature: inbox
/// The bot's notifications, newest first, as Mail lists messages: an unread dot, the title, two lines of the body,
/// the time. Swipe or ⌫ dismisses; selecting one reads it.
struct InboxList: View {
  @Bindable var sections: Sections
  @State private var search = ""
  @FocusState private var searchFocused: Bool

  private var visible: [InboxItem] { sections.inbox.filter { $0.matches(search) } }

  var body: some View {
    List(selection: $sections.inboxSelection) {
      ForEach(visible) { item in
        InboxRow(item: item).tag(item.id)
          .swipeActions(edge: .trailing) {
            Button(role: .destructive) { sections.dismiss([item.id]) } label: { Label("Dismiss", systemImage: "xmark") }
          }
          .swipeActions(edge: .leading) {
            if !item.read { Button { sections.markRead(item.id) } label: { Label("Read", systemImage: "envelope.open") }.tint(.accentColor) }
          }
          .contextMenu {
            Button("Open") { Task { await sections.open(item) } }
            if !item.read { Button("Mark as Read") { sections.markRead(item.id) } }
            Divider()
            Button("Dismiss") { sections.dismiss([item.id]) }
          }
      }
    }
    .listStyle(.sidebar)
    .onDeleteCommand { if let id = sections.inboxSelection { sections.dismiss([id]) } }
    .overlay {
      if visible.isEmpty {
        if let e = sections.inboxError, sections.inbox.isEmpty {
          ContentUnavailableView("Can't load the inbox", systemImage: "tray", description: Text(e))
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

  var body: some View {
    HStack(alignment: .top, spacing: 6) {
      Circle().fill(item.read ? Color.clear : Color.accentColor).frame(width: 8, height: 8).padding(.top, 14)
        .accessibilityLabel(item.read ? "" : "Unread")
      Badge(text: item.emoji, color: item.high ? "#E5574F" : "#5B8DEF", size: 36, emoji: true).padding(.trailing, 4)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline) {
          Text(item.title).font(.headline.weight(item.read ? .semibold : .bold)).lineLimit(1)
          Spacer(minLength: 4)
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

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .top, spacing: 14) {
          Badge(text: item.emoji, color: item.high ? "#E5574F" : "#5B8DEF", size: 52, emoji: true)
          VStack(alignment: .leading, spacing: 4) {
            Text(item.title).font(.title2.weight(.semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
              Text(Date(timeIntervalSince1970: item.createdAt).formatted(date: .complete, time: .shortened))
              if item.high { Text("·"); Label("Important", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red) }
            }
            .font(.callout).foregroundStyle(.secondary)
          }
        }
        if !item.body.isEmpty { MarkdownView(text: item.body) }
        HStack(spacing: 8) {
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
    case .chat: return String(localized: "Open Chat")
    case .skill: return String(localized: "Open Skill")
    case .inbox, nil: return url.scheme?.hasPrefix("http") == true ? String(localized: "Open Link") : String(localized: "Open")
    }
  }

  private var openIcon: String {
    guard let t = item.target, let url = URL(string: t) else { return "bubble.left.and.bubble.right" }
    switch SuslikLink(url) {
    case .meeting: return "waveform"
    case .person: return "person.crop.circle"
    case .note: return "note.text"
    default: return url.scheme?.hasPrefix("http") == true ? "safari" : "arrow.up.forward.square"
    }
  }
}
