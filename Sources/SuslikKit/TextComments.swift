import Foundation

// feature: chat.comments.selection
/// A comment on a selected fragment of a message (owner: "give comments on selected text and send them when I finish").
/// Pending per chat on this Mac until they go out as one message: its bubble is `displayText`, the bot gets `prompt`.
/// The two texts are the Android app's (TextComments.java), word for word, so the bot and the Telegram copy see the same.
public struct TextComment: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var chatId: Int64
  public var messageId: Int64
  public var quote: String
  public var text: String
  /// The commented message's date (seconds) and whether the bot wrote it.
  public var messageDate: TimeInterval
  public var fromBot: Bool
  /// Where the fragment is in the message's text, as the phone marks it (kept so its highlight survives the Mac).
  public var start: Int?
  public var end: Int?
  /// When it was written (ms), as the phone keeps it.
  public var savedAt: Int64?

  public init(id: String = UUID().uuidString, chatId: Int64, messageId: Int64, quote: String, text: String, messageDate: TimeInterval,
              fromBot: Bool, start: Int? = nil, end: Int? = nil, savedAt: Int64? = nil) {
    self.id = id
    self.chatId = chatId; self.messageId = messageId
    self.quote = String(quote.prefix(TextComment.maxQuote)); self.text = text
    self.messageDate = messageDate; self.fromBot = fromBot
    self.start = start; self.end = end; self.savedAt = savedAt
  }

  public static let maxQuote = 4000
  static let displayQuote = 90

  static func oneLine(_ s: String) -> String {
    s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
  }

  static func escapeMarkup(_ s: String) -> String {
    var out = ""
    for c in s {
      if "*_`~[]\\".contains(c) { out.append("\\") }
      out.append(c)
    }
    return out
  }

  /// A fragment for the bubble: on one line, cut at a word when it is long.
  static func shortQuote(_ quote: String, max: Int) -> String {
    let s = oneLine(quote)
    guard s.count > max else { return s }
    let head = String(s.prefix(max))
    if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) >= max / 2 {
      return String(head[..<space]).trimmingCharacters(in: .whitespaces) + "…"
    }
    return head.trimmingCharacters(in: .whitespaces) + "…"
  }

  /// The sent bubble (markdown): `1. *«fragment»* → comment` per comment, then the overall note.
  public static func displayText(_ comments: [TextComment], note: String) -> String {
    var lines: [String] = []
    for (i, c) in comments.enumerated() {
      lines.append("\(i + 1). *«\(escapeMarkup(shortQuote(c.quote, max: displayQuote)))»* → \(oneLine(c.text))")
    }
    var out = lines.joined(separator: "\n")
    let extra = note.trimmingCharacters(in: .whitespacesAndNewlines)
    if !extra.isEmpty { out += "\n\n" + extra }
    return out
  }

  /// What the bot gets: answer every comment; per comment the author and time, the exact fragment, the comment.
  public static func prompt(_ comments: [TextComment], note: String, zone: TimeZone = .current) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = "d MMM yyyy HH:mm 'UTC'XXX"
    let n = comments.count
    var b = "[Suslik text comments] The owner selected \(n) \(n == 1 ? "fragment" : "fragments") of this chat and commented on "
      + "\(n == 1 ? "it" : "each"). Answer \(n == 1 ? "the comment" : "every comment, under its number, in one reply; do not skip any")"
      + ". Where a comment asks for a change, make it or say why not.\n"
    for (i, c) in comments.enumerated() {
      b += "\nComment \(i + 1), on \(c.fromBot ? "your message" : "the owner's own message")"
      if c.messageDate > 0 { b += " of " + f.string(from: Date(timeIntervalSince1970: c.messageDate)) }
      b += ".\nFragment:\n"
      for line in c.quote.components(separatedBy: "\n") { b += "> " + line + "\n" }
      b += "His comment: " + c.text + "\n"
    }
    let extra = note.trimmingCharacters(in: .whitespacesAndNewlines)
    if !extra.isEmpty { b += "\nHis overall note: " + extra + "\n" }
    return b.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
