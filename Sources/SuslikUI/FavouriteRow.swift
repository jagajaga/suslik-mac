import SwiftUI
import SuslikKit

// feature: chat.favourites
/// One starred message in Favourites (both apps): its chat's picture and title, when it was written, its first file
/// with the file's kind (as Mail marks attachments), and three lines of it ("You: …" for his own).
public struct FavouriteRow: View {
  let favourite: Favourite
  /// The chat it is in, for its picture (nil: not in the list, an archived or deleted chat).
  let chat: Chat?

  public init(favourite: Favourite, chat: Chat?) { self.favourite = favourite; self.chat = chat }

  public var body: some View {
    let m = favourite.message
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        if let chat { AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 18) }
        Text(favourite.chatTitle.isEmpty ? String(localized: "Chat") : favourite.chatTitle)
          .font(.subheadline.weight(.semibold)).lineLimit(1)
        Spacer()
        Text(Dates.short(m.date)).font(.caption).foregroundStyle(.secondary)
      }
      if let a = m.attachments.first {
        // An icon and its name close together (a Label keeps an icon's column, which left a gap on the iPhone).
        HStack(spacing: 4) {
          Image(systemName: FileType.of(mime: a.mimeType, kind: "", name: a.name).symbol).foregroundStyle(Color.accentColor)
          Text(m.attachments.count > 1 ? "\(a.name) +\(m.attachments.count - 1)" : a.name).lineLimit(1).truncationMode(.middle)
        }
        .font(.caption)
      }
      if !m.text.isEmpty {
        Text(FavouriteRow.preview(m)).font(.callout).foregroundStyle(.secondary).lineLimit(3)
      }
    }
    .padding(.vertical, 4)
  }

  /// Three lines of the message as plain text, "You: …" for his own.
  public static func preview(_ m: Message) -> String {
    let text = Markdown.preview(m.text, limit: 220)
    let body = text.isEmpty ? (m.attachments.first.map { "📎 " + $0.name } ?? "") : text
    return m.fromBot ? body : String(localized: "You: \(body)")
  }
}
