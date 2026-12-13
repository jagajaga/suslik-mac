import CryptoKit
import Foundation

/// The gateway's JSON shapes (suslik-gateway docs/API.md), decoded leniently: unknown keys are ignored and
/// missing optional keys fall back to defaults, so a newer gateway never breaks an older app.

public struct Avatar: Codable, Hashable, Sendable {
  public var emoji: String = ""
  public var category: String = ""
  public var color: String = "#7A8B99"
  public var fileId: String?
  public var version: Int = 0

  public init(emoji: String = "", category: String = "", color: String = "#7A8B99", fileId: String? = nil, version: Int = 0) {
    self.emoji = emoji; self.category = category; self.color = color; self.fileId = fileId; self.version = version
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    emoji = (try? c.decode(String.self, forKey: .emoji)) ?? ""
    category = (try? c.decode(String.self, forKey: .category)) ?? ""
    color = (try? c.decode(String.self, forKey: .color)) ?? "#7A8B99"
    fileId = try? c.decodeIfPresent(String.self, forKey: .fileId)
    version = (try? c.decode(Int.self, forKey: .version)) ?? 0
  }
}

public struct Attachment: Codable, Hashable, Sendable, Identifiable {
  public var fileId: String
  public var name: String = "file"
  public var mimeType: String = "application/octet-stream"
  public var size: Int64 = 0
  public var width: Int = 0
  public var height: Int = 0
  public var duration: Int = 0
  public var missing: Bool = false
  /// The file on this Mac this attachment is, while its message waits to be sent. Only [local] sets it: it is never
  /// saved or read from what the server sends, whatever [fileId] starts with.
  public private(set) var localPath: String?
  public var id: String { fileId }
  public var isImage: Bool { mimeType.hasPrefix("image/") }

  /// What is saved and received: all but [localPath].
  enum CodingKeys: String, CodingKey { case fileId, name, mimeType, size, width, height, duration, missing }

  public init(fileId: String, name: String = "file", mimeType: String = "application/octet-stream", size: Int64 = 0,
              width: Int = 0, height: Int = 0) {
    self.fileId = fileId; self.name = name; self.mimeType = mimeType; self.size = size; self.width = width; self.height = height
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    fileId = (try? c.decode(String.self, forKey: .fileId)) ?? ""
    name = (try? c.decode(String.self, forKey: .name)) ?? "file"
    mimeType = (try? c.decode(String.self, forKey: .mimeType)) ?? "application/octet-stream"
    size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
    width = (try? c.decode(Int.self, forKey: .width)) ?? 0
    height = (try? c.decode(Int.self, forKey: .height)) ?? 0
    duration = (try? c.decode(Int.self, forKey: .duration)) ?? 0
    missing = (try? c.decode(Bool.self, forKey: .missing)) ?? false
  }

  /// The file at [path] on this Mac as an attachment of a waiting message (its size and, for a picture, its pixels).
  public static func local(path: String) -> Attachment {
    let u = URL(fileURLWithPath: path)
    let mime = Mime.of(u)
    let info = LocalFileInfo.of(path, mimeType: mime)
    var a = Attachment(fileId: localPrefix + path, name: u.lastPathComponent, mimeType: mime, size: info.size, width: info.width, height: info.height)
    a.localPath = path
    return a
  }
}

public struct ReplyTo: Codable, Hashable, Sendable {
  public var messageId: Int64
  public var quote: String?
  public init(messageId: Int64, quote: String? = nil) { self.messageId = messageId; self.quote = quote }
}

public struct DeliveryError: Codable, Hashable, Sendable {
  public var status: Int = 0
  public var error: String = ""
}

public struct Message: Codable, Hashable, Sendable, Identifiable {
  public var id: Int64
  public var chatId: Int64 = 0
  public var role: String = "assistant"
  public var text: String = ""
  public var date: TimeInterval = 0
  public var streaming: Bool = false
  public var clientId: String?
  public var attachments: [Attachment] = []
  public var delivery: String?
  public var deliveryError: DeliveryError?
  public var replyTo: ReplyTo?
  public var favourite: Bool = false
  public var card: Card?
  /// Widgets (bot mini-apps) are kept as raw JSON; the Mac app links to them.
  public var widget: JSONValue?
  /// The owner's @-mentions in [text] (gateway docs/MENTIONS.md).
  public var mentions: [Mention] = []
  /// What the bot ran on the owner's Mac during this reply's turn (shown as a small card under it).
  public var localTools: [LocalToolRun] = []

  public var fromBot: Bool { role != "user" }

  public init(id: Int64, chatId: Int64, role: String, text: String, date: TimeInterval, streaming: Bool = false,
              clientId: String? = nil, attachments: [Attachment] = [], delivery: String? = nil, replyTo: ReplyTo? = nil) {
    self.id = id; self.chatId = chatId; self.role = role; self.text = text; self.date = date; self.streaming = streaming
    self.clientId = clientId; self.attachments = attachments; self.delivery = delivery; self.replyTo = replyTo
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    chatId = (try? c.decode(Int64.self, forKey: .chatId)) ?? 0
    role = (try? c.decode(String.self, forKey: .role)) ?? "assistant"
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    date = (try? c.decode(TimeInterval.self, forKey: .date)) ?? 0
    streaming = (try? c.decode(Bool.self, forKey: .streaming)) ?? false
    clientId = try? c.decodeIfPresent(String.self, forKey: .clientId)
    attachments = (try? c.decode([Attachment].self, forKey: .attachments)) ?? []
    delivery = try? c.decodeIfPresent(String.self, forKey: .delivery)
    deliveryError = try? c.decodeIfPresent(DeliveryError.self, forKey: .deliveryError)
    replyTo = try? c.decodeIfPresent(ReplyTo.self, forKey: .replyTo)
    favourite = (try? c.decode(Bool.self, forKey: .favourite)) ?? false
    card = try? c.decodeIfPresent(Card.self, forKey: .card)
    widget = try? c.decodeIfPresent(JSONValue.self, forKey: .widget)
    mentions = (try? c.decodeIfPresent([Mention].self, forKey: .mentions)) ?? []
    localTools = (try? c.decodeIfPresent([LocalToolRun].self, forKey: .localTools)) ?? []
  }
}

public struct Chat: Codable, Hashable, Sendable, Identifiable {
  public var id: Int64
  public var title: String = ""
  public var origin: String = "app"
  public var archived: Bool = false
  public var pinned: Bool = false
  /// Place among the pinned chats, the server's (1 = top; 0 = not pinned or a server without an order); below 0 while
  /// a pin made here is on its way (minus when it was made, so the newest is on top).
  public var pinOrder: Int = 0
  public var muted: Bool = false
  public var markedUnread: Bool = false
  public var readOnly: Bool = false
  public var updatedAt: TimeInterval = 0
  public var lastReadId: Int64 = 0
  public var unreadCount: Int = 0
  public var meetingIds: [String] = []
  public var sourceChatIds: [Int64] = []
  public var lastMessage: Message?
  public var avatar: Avatar = Avatar()
  /// Tasks the bot is running in the background for this chat ("working in background…").
  public var backgroundRunning: Int = 0
  /// "This looks like “Golvik hotel” from 2 days ago. Continue there?": a new chat that starts what a recent one covers.
  public var continueHint: ContinueHint?
  /// A chat a combine is still making ("summarising…" under its name in the list, instead of its last message).
  public var combining: ChatCombining?

  public var displayTitle: String { title.isEmpty ? String(localized: "New chat") : title }
  public var isTelegram: Bool { origin == "telegram" }

  public init(id: Int64, title: String, updatedAt: TimeInterval = 0, unreadCount: Int = 0, lastMessage: Message? = nil,
              avatar: Avatar = Avatar(), pinned: Bool = false, origin: String = "app") {
    self.id = id; self.title = title; self.updatedAt = updatedAt; self.unreadCount = unreadCount
    self.lastMessage = lastMessage; self.avatar = avatar; self.pinned = pinned; self.origin = origin
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    origin = (try? c.decode(String.self, forKey: .origin)) ?? "app"
    archived = (try? c.decode(Bool.self, forKey: .archived)) ?? false
    pinned = (try? c.decode(Bool.self, forKey: .pinned)) ?? false
    pinOrder = (try? c.decode(Int.self, forKey: .pinOrder)) ?? 0
    muted = (try? c.decode(Bool.self, forKey: .muted)) ?? false
    markedUnread = (try? c.decode(Bool.self, forKey: .markedUnread)) ?? false
    readOnly = (try? c.decode(Bool.self, forKey: .readOnly)) ?? false
    updatedAt = (try? c.decode(TimeInterval.self, forKey: .updatedAt)) ?? 0
    lastReadId = (try? c.decode(Int64.self, forKey: .lastReadId)) ?? 0
    unreadCount = (try? c.decode(Int.self, forKey: .unreadCount)) ?? 0
    meetingIds = (try? c.decode([String].self, forKey: .meetingIds)) ?? []
    sourceChatIds = (try? c.decode([Int64].self, forKey: .sourceChatIds)) ?? []
    lastMessage = try? c.decodeIfPresent(Message.self, forKey: .lastMessage)
    avatar = (try? c.decode(Avatar.self, forKey: .avatar)) ?? Avatar()
    backgroundRunning = (try? c.decode(Int.self, forKey: .backgroundRunning)) ?? 0
    continueHint = try? c.decodeIfPresent(ContinueHint.self, forKey: .continueHint)
    combining = try? c.decodeIfPresent(ChatCombining.self, forKey: .combining)
  }
}

public struct Folder: Codable, Hashable, Sendable, Identifiable {
  public var id: Int64
  public var title: String
  public var emoji: String = ""
  public var position: Int = 0
  public var chatIds: [Int64] = []

  public init(id: Int64, title: String, emoji: String, position: Int = 0, chatIds: [Int64]) {
    self.id = id; self.title = title; self.emoji = emoji; self.position = position; self.chatIds = chatIds
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    emoji = (try? c.decode(String.self, forKey: .emoji)) ?? ""
    position = (try? c.decode(Int.self, forKey: .position)) ?? 0
    chatIds = (try? c.decode([Int64].self, forKey: .chatIds)) ?? []
  }
}

/// Something the AI proposes for the folders (GET /api/v1/folders "suggestions"): a new folder with some chats,
/// chats to add to a folder, or one folder merged into another. The owner accepts or dismisses it.
public struct FolderSuggestion: Codable, Hashable, Sendable, Identifiable {
  public enum Kind: String, Codable, Sendable { case create, add, merge, other }
  public var id: Int64
  public var kind: Kind
  /// A new folder's title and emoji (create).
  public var title: String = ""
  public var emoji: String = ""
  /// The folder the chats go to (add).
  public var folderId: Int64?
  /// The folder that goes away, and the one that takes its chats (merge).
  public var fromId: Int64?
  public var intoId: Int64?
  public var chatIds: [Int64] = []
  public var chatTitles: [String] = []
  /// The server's one-line description, e.g. `Add 2 to "📁 Folder 1"`.
  public var text: String = ""
  /// "similar" when it came from Find Similar for a folder (POST /api/v1/folders/:id/similar); empty otherwise.
  public var source: String = ""
  /// An "add" the organiser would file by itself once he trusts it ("Suslik would file this").
  public var wouldFile = false
  /// Why the server suggests it, one short line in plain words (empty from older servers).
  public var why: String = ""

  public init(id: Int64, kind: Kind, title: String = "", emoji: String = "", folderId: Int64? = nil, fromId: Int64? = nil,
              intoId: Int64? = nil, chatIds: [Int64] = [], chatTitles: [String] = [], text: String = "", source: String = "",
              wouldFile: Bool = false, why: String = "") {
    self.id = id; self.kind = kind; self.title = title; self.emoji = emoji; self.folderId = folderId
    self.fromId = fromId; self.intoId = intoId; self.chatIds = chatIds; self.chatTitles = chatTitles; self.text = text
    self.source = source; self.wouldFile = wouldFile; self.why = why
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    kind = Kind(rawValue: (try? c.decode(String.self, forKey: .kind)) ?? "") ?? .other
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    emoji = (try? c.decode(String.self, forKey: .emoji)) ?? ""
    folderId = try? c.decodeIfPresent(Int64.self, forKey: .folderId)
    fromId = try? c.decodeIfPresent(Int64.self, forKey: .fromId)
    intoId = try? c.decodeIfPresent(Int64.self, forKey: .intoId)
    chatIds = (try? c.decode([Int64].self, forKey: .chatIds)) ?? []
    chatTitles = (try? c.decode([String].self, forKey: .chatTitles)) ?? []
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    source = (try? c.decode(String.self, forKey: .source)) ?? ""
    wouldFile = (try? c.decode(Bool.self, forKey: .wouldFile)) ?? false
    why = ((try? c.decode(String.self, forKey: .why)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The folders this suggestion is about (a folder's list shows the ones about it).
  public var folderIds: [Int64] { [folderId, fromId, intoId].compactMap { $0 } }
}

/// The folders and the pending suggestions together, as GET /api/v1/folders and the live "folders" event carry them.
public struct FolderView: Sendable, Equatable {
  public var folders: [Folder]
  public var suggestions: [FolderSuggestion]
  /// The server is sorting every chat into folders again (Re-sort chats with AI; FoldersRebuild.swift).
  public var building = false
  public init(folders: [Folder], suggestions: [FolderSuggestion] = [], building: Bool = false) {
    self.folders = folders; self.suggestions = suggestions; self.building = building
  }

  /// `{"folders": [...], "suggestions": [...], "building": bool}`; a missing or malformed part is empty.
  public static func decode(_ obj: [String: Any]) -> FolderView {
    func sub<T: Decodable>(_ key: String, _ t: T.Type) -> T? {
      guard let v = obj[key], let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
      return try? JSONDecoder().decode(T.self, from: d)
    }
    return FolderView(folders: sub("folders", [Folder].self) ?? [], suggestions: sub("suggestions", [FolderSuggestion].self) ?? [],
                      building: obj["building"] as? Bool ?? false)
  }
}

/// Thinking steps of a bot turn (API.md "Thinking steps").
public struct ActivityStep: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var kind: String = "tool"
  public var label: String = ""
  public var summary: String?
  public var status: String = "running"

  public init(id: String, kind: String, label: String, summary: String?, status: String) {
    self.id = id; self.kind = kind; self.label = label; self.summary = summary; self.status = status
  }
}

public struct Activity: Codable, Hashable, Sendable {
  public var chatId: Int64
  public var runId: String = ""
  public var phase: String = "working"
  public var active: Bool = true
  public var startedAt: Double = 0
  public var thoughtMs: Double?
  public var messageId: Int64?
  public var steps: [ActivityStep] = []

  public init(chatId: Int64, runId: String, phase: String, active: Bool, startedAt: Double, steps: [ActivityStep]) {
    self.chatId = chatId; self.runId = runId; self.phase = phase; self.active = active; self.startedAt = startedAt
    self.steps = steps
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    chatId = try c.decode(Int64.self, forKey: .chatId)
    runId = (try? c.decode(String.self, forKey: .runId)) ?? ""
    phase = (try? c.decode(String.self, forKey: .phase)) ?? "working"
    active = (try? c.decode(Bool.self, forKey: .active)) ?? true
    startedAt = (try? c.decode(Double.self, forKey: .startedAt)) ?? 0
    thoughtMs = try? c.decodeIfPresent(Double.self, forKey: .thoughtMs)
    messageId = try? c.decodeIfPresent(Int64.self, forKey: .messageId)
    steps = (try? c.decode([ActivityStep].self, forKey: .steps)) ?? []
  }
}

public struct Session: Codable, Hashable, Sendable {
  public var server: String
  public var token: String
  public var ownerName: String
  public var botName: String
  /// Who this device is signed in as (GET /api/v1/me `server.id`, `user.id`): nil until it has answered once, and
  /// `serverId` nil from a server older than it. Whose this Mac's local tools are (ToolAccount).
  public var serverId: String?
  public var userId: Int64?
  public init(server: String, token: String, ownerName: String, botName: String, serverId: String? = nil, userId: Int64? = nil) {
    self.server = server; self.token = token; self.ownerName = ownerName; self.botName = botName
    self.serverId = serverId; self.userId = userId
  }

  /// Which sign-in this is, without its token: a hash of the server and the token, as Android's `NotifyReply.signIn`.
  /// A notification carries it, and a click acts only in the same sign-in. feature: notify.actions
  public var signInId: String {
    SHA256.hash(data: Data((server + "\n" + token).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
  }
}

/// A live event from GET /api/v1/events.
public enum LiveEvent: Sendable, Equatable {
  case hello(connected: Bool)
  case chat(Chat)
  case chatDeleted(Int64)
  case message(Message)
  case messagesDeleted(chatId: Int64, ids: [Int64])
  case typing(chatId: Int64, active: Bool)
  case status(connected: Bool)
  case activity(Activity)
  /// A background task changed (feature: chat.background_work).
  case background(BackgroundWork)
  case folders(FolderView)
  /// Something new in the inbox (only its id: the app asks for the item).
  case inbox(String)
  /// The pinned chats in their order, top first, after any pin, unpin or reorder on any device.
  case pins([Int64])
  /// A star given or taken on any device.
  case favourite(FavouriteChange)
  /// A chat's unsent draft set or cleared on any device (this one too), and the whole list on every connect.
  case draft(RemoteDraft)
  case drafts([RemoteDraft])
  /// Tidy up's whole view, whenever it changes (feature: chats.folders.tidy).
  case tidy(TidyView)
  /// The chat organiser's whole view, whenever it changes (Organiser.swift).
  case organiser(OrganiserView)
  /// The gateway takes this Mac's local tools (owner's devices only); a call from the bot; a call it gave up on.
  case mcpHello
  case mcpCall(LocalToolCall)
  case mcpCancel(String)
  case unknown(String)

  public static func decode(_ data: Data) -> LiveEvent? {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = obj["type"] as? String else { return nil }
    func sub<T: Decodable>(_ key: String, _ t: T.Type) -> T? {
      guard let v = obj[key], let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
      return try? JSONDecoder().decode(T.self, from: d)
    }
    func int64(_ key: String) -> Int64? { (obj[key] as? NSNumber)?.int64Value }
    switch type {
    case "hello": return .hello(connected: obj["connected"] as? Bool ?? false)
    case "chat": return sub("chat", Chat.self).map { .chat($0) }
    case "chat.deleted": return int64("chatId").map { .chatDeleted($0) }
    case "message": return sub("message", Message.self).map { .message($0) }
    case "messages.deleted":
      guard let c = int64("chatId") else { return nil }
      let ids = (obj["messageIds"] as? [NSNumber])?.map { $0.int64Value } ?? []
      return .messagesDeleted(chatId: c, ids: ids)
    case "typing": return int64("chatId").map { .typing(chatId: $0, active: obj["active"] as? Bool ?? false) }
    case "status": return .status(connected: obj["connected"] as? Bool ?? false)
    case "activity": return sub("activity", Activity.self).map { .activity($0) }
    case "background": return sub("background", BackgroundWork.self).map { .background($0) }
    case "folders": return .folders(FolderView.decode(obj))
    case "inbox": return ((obj["item"] as? [String: Any])?["id"] as? String).map { .inbox($0) } ?? .unknown(type)
    case "pins": return (obj["chatIds"] as? [NSNumber]).map { .pins($0.map(\.int64Value)) }
    case "favourite":
      guard let c = int64("chatId"), let m = int64("messageId") else { return nil }
      return .favourite(FavouriteChange(chatId: c, messageId: m, favourite: obj["favourite"] as? Bool ?? false, entry: sub("entry", Favourite.self)))
    case "draft": return sub("draft", RemoteDraft.self).map { .draft($0) }
    case "drafts": return sub("drafts", [RemoteDraft].self).map { .drafts($0) }
    case "tidy": return TidyView.decode(data).map { .tidy($0) }
    case "organiser": return OrganiserView.decode(data).map { .organiser($0) }
    case "mcp.hello": return .mcpHello
    case "mcp.call": return LocalToolCall(obj).map { .mcpCall($0) } ?? .unknown(type)
    case "mcp.cancel": return (obj["callId"] as? String).map { .mcpCancel($0) } ?? .unknown(type)
    default: return .unknown(type)
    }
  }
}

/// Any JSON value (cards and widgets are rendered from their raw shape).
public enum JSONValue: Codable, Hashable, Sendable {
  case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let b = try? c.decode(Bool.self) { self = .bool(b) }
    else if let n = try? c.decode(Double.self) { self = .number(n) }
    else if let s = try? c.decode(String.self) { self = .string(s) }
    else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
    else { self = .object(try c.decode([String: JSONValue].self)) }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let b): try c.encode(b)
    case .number(let n): try c.encode(n)
    case .string(let s): try c.encode(s)
    case .array(let a): try c.encode(a)
    case .object(let o): try c.encode(o)
    }
  }

  public subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] } else { return nil } }
  public var string: String? { if case .string(let s) = self { return s } else { return nil } }
  public var array: [JSONValue] { if case .array(let a) = self { return a } else { return [] } }
}
