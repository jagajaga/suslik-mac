import Foundation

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
    // Files not uploaded yet show from this Mac ("local:" ids, FileCache reads them in place).
    m.attachments = (uploads ?? []).map { path in
      let u = URL(fileURLWithPath: path)
      let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
      return Attachment(fileId: "local:" + path, name: u.lastPathComponent, mimeType: Mime.of(u), size: size)
    }
    return m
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
