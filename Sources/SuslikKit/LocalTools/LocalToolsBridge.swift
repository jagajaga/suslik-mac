import Foundation
import ImageIO
import UniformTypeIdentifiers

// feature: local_mcp.relay
/// A call from the bot, as the gateway forwards it on the live socket (`mcp.call`).
public struct LocalToolCall: Hashable, Sendable {
  public var callId: String
  public var server: String
  public var tool: String
  public var arguments: JSONValue
  public var chatId: Int64?
  public var chatTitle: String?
  public var timeoutMs: Int

  public init(callId: String, server: String, tool: String, arguments: JSONValue, chatId: Int64? = nil, chatTitle: String? = nil, timeoutMs: Int = 150_000) {
    self.callId = callId; self.server = server; self.tool = tool; self.arguments = arguments; self.chatId = chatId; self.chatTitle = chatTitle; self.timeoutMs = timeoutMs
  }

  init?(_ o: [String: Any]) {
    guard let id = o["callId"] as? String, let server = o["server"] as? String, let tool = o["tool"] as? String else { return nil }
    let chat = o["chat"] as? [String: Any]
    self.init(callId: id, server: server, tool: tool, arguments: JSONValue(any: o["arguments"] ?? [String: Any]()),
              chatId: (chat?["id"] as? NSNumber)?.int64Value, chatTitle: chat?["title"] as? String, timeoutMs: (o["timeoutMs"] as? NSNumber)?.intValue ?? 150_000)
  }
}

// feature: local_mcp.activity
/// What ran, under the bot's reply (the gateway's `localTools` on a message).
public struct LocalToolRun: Codable, Hashable, Sendable {
  public var server: String
  public var tool: String
  public var summary: String
  public var ok: Bool
  public var ms: Int

  public init(server: String, tool: String, summary: String, ok: Bool, ms: Int) {
    self.server = server; self.tool = tool; self.summary = summary; self.ok = ok; self.ms = ms
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    server = (try? c.decode(String.self, forKey: .server)) ?? ""
    tool = (try? c.decode(String.self, forKey: .tool)) ?? ""
    summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
    ok = (try? c.decode(Bool.self, forKey: .ok)) ?? true
    ms = (try? c.decode(Int.self, forKey: .ms)) ?? 0
  }
}

// feature: local_mcp.activity
/// Every call, one JSON line each (Application Support/Suslik/LocalTools/calls.jsonl): when, which chat, which tool,
/// a short summary of its arguments and of the answer, how long, ok or not. Never the whole answer or a picture. Kept
/// under 5 MB (the older half moves to calls.1.jsonl).
public struct CallLog: Sendable {
  public let url: URL?
  public var maxBytes = 5 << 20
  public init(url: URL?) { self.url = url }

  public struct Entry: Codable, Equatable, Sendable {
    public var at: Date
    public var chat: String
    public var server: String
    public var tool: String
    public var arguments: String
    public var ok: Bool
    public var ms: Int
    public var result: String
  }

  public func append(_ e: Entry) {
    guard let url else { return }
    let enc = JSONEncoder()
    enc.dateEncodingStrategy = .iso8601
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard var line = try? enc.encode(e) else { return }
    line.append(0x0A)
    let fm = FileManager.default
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size + line.count > maxBytes {
      let old = url.deletingPathExtension().appendingPathExtension("1.jsonl")
      try? fm.removeItem(at: old)
      try? fm.moveItem(at: url, to: old)
    }
    if let h = try? FileHandle(forWritingTo: url) {
      defer { try? h.close() }
      _ = try? h.seekToEnd()
      try? h.write(contentsOf: line)
    } else {
      try? line.write(to: url, options: .atomic)
      try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
  }

  public func entries() -> [Entry] {
    guard let url, let d = try? Data(contentsOf: url) else { return [] }
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .iso8601
    return d.split(separator: 0x0A).compactMap { try? dec.decode(Entry.self, from: Data($0)) }
  }
}

// feature: local_mcp.relay
/// The host and the gateway, over the app's live socket: the tools on offer are announced (on every connect and
/// change), the bot's calls run here and their answers go back with a one-line summary for the chat card. A call, its
/// cancel and its answer belong to the connection the call came on. Pictures are made smaller first (the socket takes
/// 8 MB; the bot needs no 5K screenshot).
@MainActor
public final class LocalToolsBridge {
  /// The connection in use: made by the first hello or call on it, by its id, so a later hello is the same one.
  private final class Link {
    let backend: Backend
    let id: UUID
    /// The server said it takes tools on this connection (`mcp.hello`).
    var offers = false
    init(backend: Backend, id: UUID) { self.backend = backend; self.id = id }
  }

  private struct CallKey: Hashable {
    var source: ObjectIdentifier
    var connection: UUID
    var callId: String
  }

  public let host: LocalToolsHost
  public var log: CallLog
  /// Hears every message sent (a check prints them).
  public var onSent: (([String: Any]) -> Void)?
  /// Whose events are listened to (the app's store), its backend, and the store that calls this bridge.
  private weak var source: AnyObject?
  private var backend: Backend?
  private weak var store: Store?
  private var link: Link?
  private var running: [CallKey: Task<Void, Never>] = [:]
  /// The server takes tools on the connection that is open now.
  public var connected: Bool { link.map { $0.offers && isCurrent($0) } ?? false }
  /// The connection in use, if any (it may have ended already).
  var linked: UUID? { link?.id }
  /// Largest picture side sent, and the size above which a picture is re-encoded.
  public var maxPicture: CGFloat = 1600
  public var pictureBytes = 700_000
  /// Makes an answer's pictures smaller, off the main thread (tests hold it).
  var resize: @Sendable ([JSONValue], CGFloat, Int) async -> [JSONValue] = { content, side, bytes in
    await Task.detached(priority: .userInitiated) { LocalToolsBridge.shrink(content, maxSide: side, limit: bytes) }.value
  }

  public init(host: LocalToolsHost, log: CallLog) {
    self.host = host
    self.log = log
    host.onToolsChanged = { [weak self] in self?.announce() }
  }

  // MARK: the connection

  /// Listens to [store] alone from now on; the one before is let go of.
  public func attach(_ store: Store) {
    attach(source: store, backend: store.backend)
    self.store = store
    store.onLocalTools = { [weak self, weak store] ev, from, connection in
      guard let store, from === store else { return }
      self?.event(ev, from: store, on: connection)
    }
  }

  /// The same without a store: whoever reads [backend]'s stream hands its events to `event`.
  public func attach(source: AnyObject, backend: Backend) {
    detach()
    self.source = source
    self.backend = backend
  }

  public func detach() {
    store?.onLocalTools = nil
    store = nil
    source = nil
    backend = nil
    link = nil
  }

  /// A live event for the tools, from [from]'s stream on [connection] (nil: that was gone before its first event).
  /// `.status(connected: false)` is the stream's end.
  public func event(_ ev: LiveEvent, from: AnyObject, on connection: UUID?) {
    guard let source, from === source else { return }
    switch ev {
    case .mcpHello:
      guard let link = open(connection) else { return }
      link.offers = true
      announce()
    case .mcpCall(let call): handle(call, from: source, on: open(connection))
    case .mcpCancel(let id):
      guard let link, link.id == connection, isCurrent(link) else { return }
      running.removeValue(forKey: CallKey(source: ObjectIdentifier(source), connection: link.id, callId: id))?.cancel()
    case .status(connected: false):
      if let link, link.id == connection { self.link = nil }
    default: break
    }
  }

  /// The link of [connection] while that is the open one: the link there is, or a new one (its offers off).
  private func open(_ connection: UUID?) -> Link? {
    guard let connection, let backend, backend.liveConnection == connection else { return nil }
    if let link, link.id == connection { return link }
    let new = Link(backend: backend, id: connection)
    link = new
    return new
  }

  /// Whether [l] is still the attached source's link, and its connection the open one.
  private func isCurrent(_ l: Link) -> Bool {
    source != nil && l === link && l.backend.liveConnection == l.id
  }

  private func send(_ message: [String: Any], on l: Link) {
    if l.backend.sendLive(message, on: l.id) { onSent?(message) }
  }

  /// Everything on offer now (the whole list; empty while "Local tools off"), to a server that takes tools.
  public func announce() {
    guard let link, link.offers, isCurrent(link) else { return }
    let servers: [[String: Any]] = host.offered.map { s in
      ["id": s.config.id, "name": s.config.name, "tools": s.tools.map { $0.wire.any }]
    }
    send(["type": "mcp.tools", "servers": servers], on: link)
  }

  // MARK: calls

  /// [link] nil: the call's connection has ended, so it is only logged.
  private func handle(_ call: LocalToolCall, from source: AnyObject, on link: Link?) {
    guard let link else {
      record(call, .error("The call's connection had ended."), at: Date(), summary: nil)
      return
    }
    let key = CallKey(source: ObjectIdentifier(source), connection: link.id, callId: call.callId)
    guard running[key] == nil else { return }
    // Now, not in the task: a Stop before the task begins counts too.
    let stops = host.stopCount(call.server)
    running[key] = Task { [weak self] in
      guard let self else { return }
      let started = Date()
      let result = await self.host.call(server: call.server, tool: call.tool, arguments: call.arguments, stops: stops,
                                        allowed: { !Task.isCancelled && self.isCurrent(link) })
      guard !Task.isCancelled else { return }
      self.running[key] = nil
      let summary = Self.summary(call, result)
      // Answered on its own connection or not at all: after the call, after the pictures, and once more in sendLive.
      if self.isCurrent(link) {
        // Re-encoding a big screenshot takes seconds: off the main thread, or the app (and its live socket) stalls.
        let content = await self.resize(result.content, self.maxPicture, self.pictureBytes)
        guard !Task.isCancelled else { return }
        if self.isCurrent(link) {
          var out: [String: Any] = ["type": "mcp.result", "callId": call.callId, "content": content.map(\.any), "isError": result.isError, "summary": summary]
          if let s = result.structured { out["structuredContent"] = s.any }
          self.send(out, on: link)
        }
      }
      self.record(call, result, at: started, summary: summary)
    }
  }

  /// The call's line in the log, answered or not.
  private func record(_ call: LocalToolCall, _ result: MCPCallResult, at started: Date, summary: String?) {
    let ms = Int(Date().timeIntervalSince(started) * 1000)
    log.append(CallLog.Entry(at: started, chat: call.chatTitle ?? call.chatId.map { "chat \($0)" } ?? "", server: call.server, tool: call.tool,
                             arguments: Self.argumentsSummary(call.arguments), ok: !result.isError, ms: ms, result: summary ?? Self.summary(call, result)))
  }

  // MARK: words for the card and the log

  /// "example.com — Example Domain": the page it went to (if any), then the answer's first line.
  public static func summary(_ call: LocalToolCall, _ result: MCPCallResult) -> String {
    let first = result.text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    var parts: [String] = []
    if let u = call.arguments["url"]?.string, let host = URL(string: u)?.host { parts.append(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) }
    if !first.isEmpty { parts.append(first) }
    else if result.content.contains(where: { $0["type"]?.string == "image" }) { parts.append(String(localized: "Picture")) }
    let s = parts.joined(separator: " — ")
    return s.count > 160 ? String(s.prefix(159)) + "…" : s
  }

  /// Keys and short values, never long text ("url=https://example.com, uid=…").
  public static func argumentsSummary(_ a: JSONValue) -> String {
    guard let o = a.object, !o.isEmpty else { return "" }
    return o.keys.sorted().map { k in
      let v: String = switch o[k]! {
      case .string(let s): s.count > 80 ? String(s.prefix(79)) + "…" : s
      case .number(let n): n.rounded() == n ? String(Int64(n)) : String(n)
      case .bool(let b): String(b)
      case .null: "null"
      case .array(let x): "[\(x.count)]"
      case .object: "{…}"
      }
      return "\(k)=\(v)"
    }.joined(separator: ", ")
  }

  // MARK: pictures

  /// Pictures larger than `limit` bytes of base64 as smaller JPEGs; anything else as it is. Seconds of work for a big
  /// screenshot: never on the main thread.
  nonisolated static func shrink(_ content: [JSONValue], maxSide: CGFloat, limit: Int) -> [JSONValue] {
    content.map { item in
      guard item["type"]?.string == "image", let b64 = item["data"]?.string, b64.count > limit,
            let data = Data(base64Encoded: b64), let small = jpeg(data, maxSide: maxSide, limit: limit) else { return item }
      return .object(["type": .string("image"), "mimeType": .string("image/jpeg"), "data": .string(small.base64EncodedString())])
    }
  }

  /// The picture as a JPEG no larger than `maxSide` (and smaller again until it fits `limit` bytes of base64).
  nonisolated static func jpeg(_ data: Data, maxSide: CGFloat, limit: Int) -> Data? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    var side = maxSide
    for quality in [0.8, 0.7, 0.6, 0.5] {
      let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                   kCGImageSourceCreateThumbnailWithTransform: true]
      guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
      let out = NSMutableData()
      guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
      CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
      guard CGImageDestinationFinalize(dest) else { return nil }
      if (out.length * 4 / 3) <= limit || quality == 0.5 { return out as Data }
      side *= 0.8
    }
    return nil
  }
}
