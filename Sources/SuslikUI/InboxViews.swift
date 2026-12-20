import SwiftUI
import SuslikKit

// feature: inbox
/// One notification in the Inbox list, as Mail lists messages: an unread dot, the picture, the title, two lines of
/// the body, the time. The same row on the Mac and the iPhone.
public struct InboxRow: View {
  let item: InboxItem
  /// Read or dismissed offline, waiting for the server (feature: offline.cache).
  var pending = false

  public init(item: InboxItem, pending: Bool = false) {
    self.item = item
    self.pending = pending
  }

  public var body: some View {
    HStack(alignment: .top, spacing: 6) {
      Circle().fill(item.read ? Color.clear : Color.accentColor).frame(width: 8, height: 8).padding(.top, 14)
        .accessibilityLabel(item.read ? "" : String(localized: "Unread"))
      Badge(text: item.emoji, color: InboxLook.color(item), size: 36, emoji: true).padding(.trailing, 4)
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

/// The Inbox's colours and the words of an item's Open button, by where it leads.
public enum InboxLook {
  static func proposal(_ url: URL) -> Bool { url.scheme?.lowercased() == "suslik" && url.host()?.lowercased() == "connector-proposal" }

  public static func color(_ item: InboxItem) -> String { item.high ? "#E5574F" : "#5B8DEF" }

  public static func openTitle(_ item: InboxItem) -> String {
    guard let t = item.target, let url = URL(string: t) else { return String(localized: "Open Chat") }
    // feature: connect.proposals
    // An add-on or connector the assistant proposed (suslik://connector-proposal/<id>): its approval sheet.
    if proposal(url) { return String(localized: "Review and Approve") }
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

  public static func openIcon(_ item: InboxItem) -> String {
    guard let t = item.target, let url = URL(string: t) else { return "bubble.left.and.bubble.right" }
    if proposal(url) { return "checkmark.shield" }
    switch SuslikLink(url) {
    case .meeting: return "waveform"
    case .person: return "person.crop.circle"
    case .note: return "note.text"
    case .workspace: return "doc.text"
    default: return url.scheme?.hasPrefix("http") == true ? "safari" : "arrow.up.forward.square"
    }
  }
}

// feature: inbox.open, inbox.reply
/// One notification: the whole text (each app draws its Markdown: [text]), Open (its link or its chat), the bot's
/// buttons, and Reply. The Mac shows it beside its list, the iPhone as a page; the steps are the caller's.
public struct InboxItemPage<Content: View>: View {
  let item: InboxItem
  let open: () async -> Void
  let act: (InboxItem.Action) async -> Void
  /// True when the reply went (the field empties).
  let reply: (String) async -> Bool
  let text: Content
  @State private var draft = ""
  @State private var busy = false

  public init(item: InboxItem, open: @escaping () async -> Void, act: @escaping (InboxItem.Action) async -> Void,
              reply: @escaping (String) async -> Bool, @ViewBuilder text: () -> Content) {
    self.item = item
    self.open = open
    self.act = act
    self.reply = reply
    self.text = text()
  }

  private func when(full: Bool) -> some View {
    Text(When.dateTime(Date(timeIntervalSince1970: item.createdAt), full: full)).lineLimit(1)
  }

  @ViewBuilder private func important(dot: Bool) -> some View {
    if item.high {
      if dot { Text("·") }
      Label("Important", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red).lineLimit(1)
    }
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .top, spacing: 14) {
        Badge(text: item.emoji, color: InboxLook.color(item), size: 52, emoji: true)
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
      if !item.body.isEmpty { text }
      // On a second row where they do not fit side by side: never cut ("Open Me…", "Remind in 10…" at 900 wide,
      // Looks run 43961059552, 25-inbox).
      FlowRow(spacing: 8) {
        Button { Task { busy = true; await open(); busy = false } } label: {
          Label(InboxLook.openTitle(item), systemImage: InboxLook.openIcon(item))
        }
        .buttonStyle(.borderedProminent)
        ForEach(item.actions) { a in
          Button(a.label) { Task { busy = true; await act(a); busy = false } }.buttonStyle(.bordered)
        }
        if busy { ProgressView().controlSize(.small) }
      }
      .disabled(busy)
      .controlSize(.large)
      if item.takesReply {
        Divider()
        VStack(alignment: .leading, spacing: 6) {
          Text("Reply").font(.headline)
          HStack(alignment: .bottom, spacing: 8) {
            TextField("Write to Суслик about this…", text: $draft, axis: .vertical)
              .textFieldStyle(.roundedBorder).lineLimit(1...5)
              .onSubmit(send)
            Button("Send", action: send).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
              .keyboardShortcut(.return, modifiers: .command)
          }
          Text("Your reply opens a chat about this with Суслик.").font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func send() {
    let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    Task {
      busy = true
      if await reply(t) { draft = "" }
      busy = false
    }
  }
}
