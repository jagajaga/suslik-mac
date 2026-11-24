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
/// change), the bot's calls run here and their answers go back with a one-line summary for the chat card. Pictures
/// are made smaller first (the socket takes 8 MB; the bot needs no 5K screenshot).
@MainActor
public final class LocalToolsBridge {
  public let host: LocalToolsHost
  public var log: CallLog
  /// Sends one message on the live socket; false when there is none.
  private let send: @MainActor ([String: Any]) -> Bool
  private var running: [String: Task<Void, Never>] = [:]
  public private(set) var connected = false
  /// Largest picture side sent, and the size above which a picture is re-encoded.
  public var maxPicture: CGFloat = 1600
  public var pictureBytes = 700_000

  public init(host: LocalToolsHost, log: CallLog, send: @escaping @MainActor ([String: Any]) -> Bool) {
    self.host = host
    self.log = log
    self.send = send
    host.onToolsChanged = { [weak self] in self?.announce() }
  }

  /// The live socket (re)connected, or the server said it takes tools (`mcp.hello`).
  public func liveConnected() {
    connected = true
    announce()
  }

  public func liveDisconnected() {
    connected = false
  }

  /// Everything on offer now (the whole list; empty while "Local tools off").
  public func announce() {
    guard connected else { return }
    let servers: [[String: Any]] = host.offered.map { s in
      ["id": s.config.id, "name": s.config.name, "tools": s.tools.map { $0.wire.any }]
    }
    _ = send(["type": "mcp.tools", "servers": servers])
  }

  public func handle(_ call: LocalToolCall) {
    guard running[call.callId] == nil else { return }
    running[call.callId] = Task { [weak self] in
      guard let self else { return }
      let started = Date()
      let result = await self.host.call(server: call.server, tool: call.tool, arguments: call.arguments)
      guard !Task.isCancelled else { return }
      self.running[call.callId] = nil
      // Re-encoding a big screenshot takes seconds: off the main thread, or the app (and its live socket) stalls.
      let (side, bytes) = (self.maxPicture, self.pictureBytes)
      let raw = result.content
      let content = await Task.detached(priority: .userInitiated) { Self.shrink(raw, maxSide: side, limit: bytes) }.value
      guard !Task.isCancelled else { return }
      let summary = Self.summary(call, result)
      let ms = Int(Date().timeIntervalSince(started) * 1000)
      var out: [String: Any] = ["type": "mcp.result", "callId": call.callId, "content": content.map(\.any), "isError": result.isError, "summary": summary]
      if let s = result.structured { out["structuredContent"] = s.any }
      _ = self.send(out)
      self.log.append(CallLog.Entry(at: started, chat: call.chatTitle ?? call.chatId.map { "chat \($0)" } ?? "", server: call.server, tool: call.tool,
                                    arguments: Self.argumentsSummary(call.arguments), ok: !result.isError, ms: ms, result: summary))
    }
  }

  /// The gateway gave up on a call (timeout): it stops here too.
  public func cancel(_ callId: String) {
    running.removeValue(forKey: callId)?.cancel()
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
