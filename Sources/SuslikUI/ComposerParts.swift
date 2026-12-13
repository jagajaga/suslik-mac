import SwiftUI
import SuslikKit

// The message field's pieces both Apple apps show: what a message replies to, the reply being written, and comments on
// selected fragments waiting to go with the next message.

// feature: chat.reply
public struct ReplyHeader: View {
  let reply: ReplyTo
  let chat: Chat
  let store: Store
  var show: () -> Void = {}

  public init(reply: ReplyTo, chat: Chat, store: Store, show: @escaping () -> Void = {}) {
    self.reply = reply; self.chat = chat; self.store = store; self.show = show
  }

  public var body: some View {
    Button(action: show) { header }
      .buttonStyle(.plain)
      .help("Show the original message")
  }

  private var header: some View {
    let target = store.messages[chat.id]?.first { $0.id == reply.messageId }
    return HStack(spacing: 6) {
      Rectangle().fill(Color.accentColor).frame(width: 3)
      VStack(alignment: .leading, spacing: 1) {
        Text(target?.fromBot == false ? "You" : "Суслик").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
        Text(reply.quote ?? Markdown.preview(target?.text ?? "…", limit: 90)).font(.caption).lineLimit(2).foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4).padding(.trailing, 8)
    .fixedSize(horizontal: false, vertical: true)
    .contentShape(Rectangle())
  }
}

/// Over the message field while replying: what the reply quotes (the fragment, or the start of the message), × drops it.
public struct ReplyBar: View {
  let message: Message
  var quote: String? = nil
  let cancel: () -> Void

  public init(message: Message, quote: String? = nil, cancel: @escaping () -> Void) {
    self.message = message; self.quote = quote; self.cancel = cancel
  }

  public var body: some View {
    HStack {
      Image(systemName: "arrowshape.turn.up.left").foregroundStyle(Color.accentColor)
      Text(quote.map { "«\($0.replacingOccurrences(of: "\n", with: " "))»" } ?? Markdown.preview(message.text, limit: 80))
        .lineLimit(1).foregroundStyle(.secondary)
      Spacer()
      Button(action: cancel) { Image(systemName: "xmark.circle.fill") }
        .buttonStyle(.borderless)
        .help("Don't reply")
        .accessibilityLabel("Don't reply")
    }
    .font(.callout)
  }
}

/// Writing a comment on a selected fragment: the fragment, then the comment (Return saves, Esc cancels).
public struct CommentEditor: View {
  let comment: TextComment
  let save: (String) -> Void
  @State private var text: String
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool

  public init(comment: TextComment, save: @escaping (String) -> Void) {
    self.comment = comment; self.save = save
    _text = State(initialValue: comment.text)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(comment.text.isEmpty ? "Comment" : "Edit Comment").font(.headline)
      HStack(alignment: .top, spacing: 8) {
        Rectangle().fill(Color.accentColor).frame(width: 3)
        Text(comment.quote).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
      }
      .fixedSize(horizontal: false, vertical: true)
      TextField("Your comment", text: $text, axis: .vertical)
        .lineLimit(3...8)
        .textFieldStyle(.roundedBorder)
        .focused($focused)
      Text("Sent with your next message, together with any other comments in this chat.")
        .font(.caption).foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(comment.text.isEmpty ? "Add Comment" : "Save") { save(text.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(20)
    #if os(macOS)
    .frame(width: 440)
    #else
    .frame(maxHeight: .infinity, alignment: .top)
    .presentationDetents([.medium, .large])
    #endif
    .onAppear { focused = true }
  }
}

// feature: chat.comments.selection
/// The comments waiting to go with the next message: a count, then each fragment and comment (click to edit, × removes).
public struct CommentsTray: View {
  let comments: [TextComment]
  let edit: (TextComment) -> Void
  let remove: (TextComment) -> Void
  @State private var open = true

  public init(comments: [TextComment], edit: @escaping (TextComment) -> Void, remove: @escaping (TextComment) -> Void) {
    self.comments = comments; self.edit = edit; self.remove = remove
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button { withAnimation(.snappy) { open.toggle() } } label: {
        HStack(spacing: 6) {
          Image(systemName: "text.bubble")
          Text("\(comments.count) comments").fontWeight(.semibold)
          Text("· sent with your next message").foregroundStyle(.secondary)
          Spacer()
          Image(systemName: open ? "chevron.down" : "chevron.up").foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if open {
        ForEach(Array(comments.enumerated()), id: \.element.id) { i, c in
          HStack(alignment: .top, spacing: 8) {
            Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
              Text("«\(c.quote.replacingOccurrences(of: "\n", with: " "))»").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
              Text(c.text).lineLimit(2)
            }
            Spacer(minLength: 4)
            Button { remove(c) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
              .buttonStyle(.borderless).help("Remove this comment")
              .accessibilityLabel("Remove this comment")
          }
          .contentShape(Rectangle())
          .onTapGesture { edit(c) }
        }
      }
    }
    .font(.callout)
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}
