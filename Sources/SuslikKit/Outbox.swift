import Foundation
import Synchronization

// feature: chat.attach
/// Messages typed while the server could not be reached (as the Android app's Outbox): kept on disk, shown in the
/// chat as "sending", sent in order per chat when the connection is back. The server is idempotent per clientId,
/// so a retry after an answer was lost never makes a duplicate.
public struct PendingSend: Codable, Hashable, Sendable, Identifiable {
  public var clientId: String
  public var chatId: Int64
  public var text: String
  public var fileIds: [String]
  public var replyTo: ReplyTo?
  /// What the bot gets instead of the text (comments on selected text); nil for an ordinary message.
  public var prompt: String?
  /// The @-mentions in [text].
  public var mentions: [Mention]?
  public var createdAt: TimeInterval
  public var attempts: Int = 0
  public var failed: String?
  /// Files on this Mac still to upload (paths), in order; their ids join [fileIds] one by one as they are uploaded, so
  /// a send that failed half way resumes where it stopped. Nil in outboxes written before uploads went through here.
  public var uploads: [String]?
  /// The files of [fileIds] uploaded from this Mac: server id → the path it was sent from. The bubble keeps drawing
  /// them from here until the server's message replaces it (an uploaded file must not vanish from a send still waiting).
  public var uploaded: [String: String]?
  public var id: String { clientId }

  /// Files a message can hold (the Android app's AlbumPlan.MAX_FILES; Telegram's album limit too).
  public static let maxFiles = 20

  public init(chatId: Int64, text: String, fileIds: [String] = [], replyTo: ReplyTo? = nil, prompt: String? = nil, clientId: String = UUID().uuidString,
              createdAt: TimeInterval = Date().timeIntervalSince1970) {
    self.clientId = clientId; self.chatId = chatId; self.text = text; self.fileIds = fileIds; self.replyTo = replyTo; self.prompt = prompt
    self.createdAt = createdAt
  }

  /// A negative id, stable across launches (String.hashValue is seeded per process), so the bubble keeps its place.
  public static func localId(_ clientId: String) -> Int64 {
    var h: UInt64 = 1469598103934665603
    for b in clientId.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
    return -Int64(h % 1_000_000_000_000) - 1
  }

  /// How the waiting message looks in the chat until the server's copy replaces it.
  public var localMessage: Message {
    var m = Message(id: PendingSend.localId(clientId), chatId: chatId, role: "user", text: text,
                    date: createdAt, clientId: clientId, delivery: failed == nil ? "sending" : "failed", replyTo: replyTo)
    m.mentions = mentions ?? []
    if let failed { m.deliveryError = DeliveryError(status: 0, error: failed) }
    // Files on this Mac (uploaded, then still to upload, in the order they go) show from here: "local:" ids, which
    // ChatImage and FileCache read in place. Their pixel size goes with them, so the bubble has its final shape before
    // the picture is decoded (and keeps it when the server's copy takes over).
    let mine = fileIds.compactMap { uploaded?[$0] } + (uploads ?? [])
    m.attachments = mine.map(Attachment.local(path:))
    return m
  }
}

public extension Attachment {
  /// The id prefix of a file on this Mac that the server does not have yet ("local:/Users/…/Pasted Image.png").
  static let localPrefix = "local:"

  /// The file at [path] on this Mac as an attachment of a waiting message (its size and, for a picture, its pixels).
  static func local(path: String) -> Attachment {
    let u = URL(fileURLWithPath: path)
    let mime = Mime.of(u)
    let info = LocalFileInfo.of(path, mimeType: mime)
    return Attachment(fileId: localPrefix + path, name: u.lastPathComponent, mimeType: mime, size: info.size, width: info.width, height: info.height)
  }

  /// The file on this Mac this attachment is, while its message waits to be sent.
  var localPath: String? { fileId.hasPrefix(Attachment.localPrefix) ? String(fileId.dropFirst(Attachment.localPrefix.count)) : nil }
}

// feature: chat.images
/// Where a chat picture's pixels come from.
public enum PictureSource: Hashable, Sendable {
  /// A file on this Mac in a message still waiting for the server (the outbox bubble).
  case local(path: String)
  /// The server's copy. [sentFrom]: the file on this Mac it was uploaded from, drawn until the server's copy is ready, so
  /// the switch from the waiting bubble to the sent one shows the same picture at the same size.
  case server(fileId: String, sentFrom: String?)

  /// [sentFrom]: files this Mac sent, server id → path (Store.sentFrom).
  public static func of(_ a: Attachment, sentFrom: [String: String]) -> PictureSource {
    if let path = a.localPath { return .local(path: path) }
    return .server(fileId: a.fileId, sentFrom: sentFrom[a.fileId])
  }
}

/// A file's size and a picture's pixels, read once per version of the file (a waiting message is drawn many times;
/// ImageIO reads only the header).
enum LocalFileInfo {
  struct Info: Sendable { var size: Int64 = 0; var width = 0; var height = 0 }
  private static let memo = Mutex<[String: (stamp: String, info: Info)]>([:])

  static func of(_ path: String, mimeType: String) -> Info {
    let attrs = try? FileManager.default.attributesOfItem(atPath: path)
    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    let stamp = "\(size):\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    if let hit = memo.withLock({ $0[path] }), hit.stamp == stamp { return hit.info }
    var info = Info(size: size)
    if mimeType.hasPrefix("image/") {
      let meta = FileMeta.of(URL(fileURLWithPath: path), mimeType: mimeType)
      info.width = meta.width; info.height = meta.height
    }
    memo.withLock { $0[path] = (stamp, info) }
    return info
  }
}

// feature: chat.outbox
public final class Outbox: @unchecked Sendable {
  private let url: URL?
  private let lock = NSLock()
  private var items: [PendingSend] = []

  /// `url` nil keeps the outbox in memory only (tests, demo).
  public init(url: URL?) {
    self.url = url
    if let url, let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([PendingSend].self, from: data) {
      items = saved
    }
  }

  public var all: [PendingSend] { lock.withLock { items } }
  public func pending(chatId: Int64) -> [PendingSend] { all.filter { $0.chatId == chatId } }

  public func add(_ p: PendingSend) { lock.withLock { items.append(p) }; save() }
  public func remove(clientId: String) { lock.withLock { items.removeAll { $0.clientId == clientId } }; save() }
  public func update(_ p: PendingSend) {
    lock.withLock { if let i = items.firstIndex(where: { $0.clientId == p.clientId }) { items[i] = p } }
    save()
  }

  /// The next message of every chat (oldest first per chat), so one chat's stuck send never blocks another.
  public func nextPerChat() -> [PendingSend] {
    var seen = Set<Int64>()
    return all.sorted { $0.createdAt < $1.createdAt }.filter { $0.failed == nil && seen.insert($0.chatId).inserted }
  }

  private func save() {
    guard let url else { return }
    let snapshot = all
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
  }
}
