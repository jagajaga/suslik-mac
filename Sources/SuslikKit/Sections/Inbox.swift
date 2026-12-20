import Foundation

/// One of the bot's notifications (GET /api/v1/inbox, gateway src/inbox.js): what happened, where it leads (`target`, a
/// suslik:// or https:// link) or the chat it starts (`chatId`, made on first open, reply or action), up to 3 buttons.
public struct InboxItem: Hashable, Sendable, Identifiable {
  public struct Action: Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public init(id: String, label: String) { self.id = id; self.label = label }
  }

  public var id: String
  public var title: String
  public var body: String
  public var kind: String
  public var priority: String
  public var target: String?
  public var actions: [Action]
  /// Unix seconds.
  public var createdAt: TimeInterval
  public var read: Bool
  public var chatId: Int64?

  public init(id: String, title: String, body: String = "", kind: String = "info", priority: String = "normal", target: String? = nil,
              actions: [Action] = [], createdAt: TimeInterval, read: Bool = false, chatId: Int64? = nil) {
    self.id = id; self.title = title; self.body = body; self.kind = kind; self.priority = priority; self.target = target
    self.actions = actions; self.createdAt = createdAt; self.read = read; self.chatId = chatId
  }

  init(_ j: J) {
    id = j["id"].string
    title = j["title"].string
    body = j["body"].string
    kind = j["kind"].str ?? "info"
    priority = j["priority"].str ?? "normal"
    target = j["target"].str
    actions = j["actions"].array.compactMap { a in a["id"].str.map { Action(id: $0, label: a["label"].str ?? $0) } }
    createdAt = j["createdAt"].double ?? 0
    read = j["read"].bool ?? false
    chatId = j["chatId"].int64
  }

  public var high: Bool { priority == "high" }
  /// Whether he can write back to the bot from it. Not on someone's question to him (kind `asks`): a text typed there
  /// reads as the answer to the person who asked, and it would go to his own chat with the bot. Asks answers it.
  public var takesReply: Bool { kind != "asks" }

  /// The row's picture, by kind (as on the phone).
  public var emoji: String {
    switch kind {
    case "meeting": "🎙"
    case "reminder": "⏰"
    case "email": "✉️"
    case "security": "🔒"
    case "backup": "💾"
    case "birthday": "🎂"
    case "brief": "☀️"
    case "money": "💰"
    default: "🔔"
    }
  }

  /// Two lines of the body as plain text.
  public var preview: String { Markdown.preview(body, limit: 220) }

  public func matches(_ q: String) -> Bool {
    let q = q.trimmingCharacters(in: .whitespaces)
    return q.isEmpty || title.localizedCaseInsensitiveContains(q) || body.localizedCaseInsensitiveContains(q)
  }
}

/// What opening an inbox item leads to.
public enum InboxOpen: Hashable, Sendable {
  case target(String)
  case chat(Int64)
}
