import Foundation
import Synchronization

// feature: local_mcp.host
// The Model Context Protocol as a client: one connection to one local server (the design notes).

public extension JSONValue {
  /// From what JSONSerialization gives (NSNumber booleans stay booleans).
  init(any: Any?) {
    switch any {
    case nil, is NSNull: self = .null
    case let n as NSNumber:
      self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
    case let s as String: self = .string(s)
    case let a as [Any]: self = .array(a.map { JSONValue(any: $0) })
    case let o as [String: Any]: self = .object(o.mapValues { JSONValue(any: $0) })
    default: self = .null
    }
  }

  /// For JSONSerialization (whole numbers as integers).
  var any: Any {
    switch self {
    case .null: return NSNull()
    case .bool(let b): return b
    case .number(let n): return n.rounded() == n && abs(n) < 9e15 ? Int64(n) as Any : n
    case .string(let s): return s
    case .array(let a): return a.map(\.any)
    case .object(let o): return o.mapValues(\.any)
    }
  }

  var object: [String: JSONValue]? { if case .object(let o) = self { return o } else { return nil } }
  var bool: Bool? { if case .bool(let b) = self { return b } else { return nil } }
  var number: Double? { if case .number(let n) = self { return n } else { return nil } }

  static func parse(_ data: Data) -> JSONValue? {
    guard let o = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
    return JSONValue(any: o)
  }

  func data() -> Data { (try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("null".utf8) }
}

/// The stdio transport's framing: one JSON-RPC message per line, UTF-8, no newline inside a message. Reads come in
/// any size: a message split over reads is joined, several in one read are split, a line that is not JSON (a server
/// that prints a banner to stdout) is handed back as junk and skipped.
public struct LineFramer: Sendable {
  private var buffer = Data()
  /// A line longer than this is dropped whole (a broken server must not eat the Mac's memory).
  public var maxLine: Int
  public init(maxLine: Int = 64 << 20) { self.maxLine = maxLine }

  public enum Item: Equatable, Sendable { case message(JSONValue), junk(String) }

  public mutating func feed(_ chunk: Data) -> [Item] {
    buffer.append(chunk)
    var out: [Item] = []
    while let nl = buffer.firstIndex(of: 0x0A) {
      var line = buffer[buffer.startIndex..<nl]
      buffer.removeSubrange(buffer.startIndex...nl)
      if line.last == 0x0D { line = line.dropLast() }
      if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { continue }
      if let v = JSONValue.parse(Data(line)), v.object != nil || !v.array.isEmpty { out.append(.message(v)) }
      else { out.append(.junk(String(decoding: line.prefix(300), as: UTF8.self))) }
    }
    if buffer.count > maxLine {
      out.append(.junk("(a line over \(maxLine >> 20) MB was dropped)"))
      buffer.removeAll()
    }
    return out
  }

  public static func encode(_ message: JSONValue) -> Data {
    var d = message.data()
    d.append(0x0A)
    return d
  }
}

public struct MCPError: Error, LocalizedError, Equatable, Sendable {
  public var code: Int
  public var message: String
  public init(code: Int, message: String) { self.code = code; self.message = message }
  public var errorDescription: String? { message }
  public static func closed(_ why: String) -> MCPError { MCPError(code: -32000, message: why) }
  public static func timeout(_ what: String, _ s: Double) -> MCPError { MCPError(code: -32001, message: "\(what) did not answer within \(Int(s)) s") }
}

/// How messages reach a server and come back. `start` hands every message and the end of the connection to the
/// callbacks; `send` writes one message.
public protocol MCPTransport: AnyObject, Sendable {
  func start(onMessage: @escaping @Sendable (JSONValue) -> Void, onClose: @escaping @Sendable (String) -> Void) throws
  func send(_ message: JSONValue) async throws
  func close()
}

/// A tool as the server describes it.
public struct MCPTool: Codable, Hashable, Sendable, Identifiable {
  public var name: String
  public var title: String?
  public var description: String
  public var inputSchema: JSONValue
  public var annotations: JSONValue?
  public var id: String { name }
  public init(name: String, title: String? = nil, description: String = "", inputSchema: JSONValue = .object(["type": .string("object")]), annotations: JSONValue? = nil) {
    self.name = name; self.title = title; self.description = description; self.inputSchema = inputSchema; self.annotations = annotations
  }

  init?(_ v: JSONValue) {
    guard let name = v["name"]?.string, !name.isEmpty else { return nil }
    self.name = name
    title = v["title"]?.string
    description = v["description"]?.string ?? ""
    inputSchema = v["inputSchema"] ?? .object(["type": .string("object")])
    annotations = v["annotations"]
  }

  /// The server says the tool only reads (MCP annotations).
  public var readOnly: Bool { annotations?["readOnlyHint"]?.bool == true }

  var wire: JSONValue {
    var o: [String: JSONValue] = ["name": .string(name), "description": .string(description), "inputSchema": inputSchema]
    if let annotations { o["annotations"] = annotations }
    return .object(o)
  }
}

/// A tool's answer: MCP content (text, image, audio, resources) as is.
public struct MCPCallResult: Sendable, Equatable {
  public var content: [JSONValue]
  public var isError: Bool
  public var structured: JSONValue?
  public init(content: [JSONValue], isError: Bool = false, structured: JSONValue? = nil) { self.content = content; self.isError = isError; self.structured = structured }
  public static func error(_ text: String) -> MCPCallResult { MCPCallResult(content: [.object(["type": .string("text"), "text": .string(text)])], isError: true) }
  /// All its text, joined.
  public var text: String { content.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }.joined(separator: "\n") }
}

/// One connection to an MCP server: requests matched to answers by id, each with a deadline; the server's own
/// requests answered (ping) or refused; its notifications handed on.
public final class MCPClient: @unchecked Sendable {
  public static let protocolVersion = "2025-06-18"
  private let transport: MCPTransport
  private struct State {
    var next = 1
    var waiting: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    var closed: String?
  }
  private let state = Mutex(State())
  private let onNotification: @Sendable (String, JSONValue?) -> Void
  private let onClose: @Sendable (String) -> Void
  public private(set) var serverInfo: JSONValue?

  public init(transport: MCPTransport, onNotification: @escaping @Sendable (String, JSONValue?) -> Void = { _, _ in },
              onClose: @escaping @Sendable (String) -> Void = { _ in }) {
    self.transport = transport
    self.onNotification = onNotification
    self.onClose = onClose
  }

  /// Opens the connection and does the MCP handshake (initialize, then notifications/initialized).
  public func connect(timeout: Double = 120) async throws {
    if let why = state.withLock({ $0.closed }) { throw MCPError.closed(why) }
    try transport.start(onMessage: { [weak self] m in self?.received(m) }, onClose: { [weak self] why in self?.closed(why) })
    let r = try await request("initialize", [
      "protocolVersion": .string(Self.protocolVersion),
      "capabilities": .object([:]),
      "clientInfo": .object(["name": .string("Suslik for macOS"), "version": .string(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")]),
    ], timeout: timeout)
    serverInfo = r["serverInfo"]
    try await transport.send(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
  }

  /// Every tool (all pages).
  public func listTools(timeout: Double = 60) async throws -> [MCPTool] {
    var out: [MCPTool] = []
    var cursor: String?
    for _ in 0..<50 {
      var params: [String: JSONValue] = [:]
      if let cursor { params["cursor"] = .string(cursor) }
      let r = try await request("tools/list", params, timeout: timeout)
      out += r["tools"]?.array.compactMap(MCPTool.init) ?? []
      guard let c = r["nextCursor"]?.string, !c.isEmpty else { break }
      cursor = c
    }
    return out
  }

  public func callTool(_ name: String, arguments: JSONValue, timeout: Double = 120) async throws -> MCPCallResult {
    let r = try await request("tools/call", ["name": .string(name), "arguments": arguments.object == nil ? .object([:]) : arguments], timeout: timeout)
    return MCPCallResult(content: r["content"]?.array ?? [], isError: r["isError"]?.bool == true, structured: r["structuredContent"])
  }

  public func request(_ method: String, _ params: [String: JSONValue], timeout: Double) async throws -> JSONValue {
    let id: Int = try state.withLock { s in
      if let why = s.closed { throw MCPError.closed(why) }
      defer { s.next += 1 }
      return s.next
    }
    let message = JSONValue.object(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string(method), "params": .object(params)])
    let deadline = Task { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      if Task.isCancelled { return }
      self?.fail(id, MCPError.timeout(method, timeout))
      // Tell the server to stop working on it.
      try? await self?.transport.send(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/cancelled"),
                                                "params": .object(["requestId": .number(Double(id)), "reason": .string("timeout")])]))
    }
    defer { deadline.cancel() }
    return try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSONValue, Error>) in
      let closed: String? = state.withLock { s in
        if let why = s.closed { return why }
        s.waiting[id] = c
        return nil
      }
      if let closed { c.resume(throwing: MCPError.closed(closed)); return }
      Task {
        do { try await transport.send(message) } catch { self.fail(id, error) }
      }
    }
  }

  private func fail(_ id: Int, _ error: Error) {
    state.withLock { $0.waiting.removeValue(forKey: id) }?.resume(throwing: error)
  }

  private func received(_ m: JSONValue) {
    if case .array(let batch) = m { for x in batch { received(x) }; return }
    let method = m["method"]?.string
    let idValue = m["id"]
    if let method {
      if let idValue, idValue != .null {
        // The server asks us something: ping is answered, anything else refused (we offer no sampling, roots…).
        let reply: JSONValue = method == "ping"
          ? .object(["jsonrpc": .string("2.0"), "id": idValue, "result": .object([:])])
          : .object(["jsonrpc": .string("2.0"), "id": idValue, "error": .object(["code": .number(-32601), "message": .string("Not supported by this client")])])
        Task { try? await transport.send(reply) }
      } else {
        onNotification(method, m["params"])
      }
      return
    }
    guard let n = idValue?.number else { return }
    let id = Int(n)
    guard let c = state.withLock({ $0.waiting.removeValue(forKey: id) }) else { return }
    if let e = m["error"] {
      c.resume(throwing: MCPError(code: Int(e["code"]?.number ?? -32603), message: e["message"]?.string ?? "error"))
    } else {
      c.resume(returning: m["result"] ?? .object([:]))
    }
  }

  private func closed(_ why: String) {
    let (first, waiting) = state.withLock { s -> (Bool, [CheckedContinuation<JSONValue, Error>]) in
      let first = s.closed == nil
      if first { s.closed = why }
      defer { s.waiting.removeAll() }
      return (first, Array(s.waiting.values))
    }
    for c in waiting { c.resume(throwing: MCPError.closed(why)) }
    if first { onClose(why) }
  }

  public func close() {
    transport.close()
    closed("closed")
  }
}
