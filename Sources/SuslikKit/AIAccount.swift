// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Observation

public enum AIAccount: String, Codable, CaseIterable, Sendable {
  case claude, codex, claudeKey = "claude-key", codexKey = "codex-key"

  public static let controlID = "suslik-ai"
  public var billed: Bool { self == .claudeKey || self == .codexKey }
  public var title: String {
    switch self {
    case .claude: "Claude"
    case .codex: "Codex"
    case .claudeKey: String(localized: "Claude API key")
    case .codexKey: String(localized: "Codex API key")
    }
  }

  public struct Circle: Codable, Equatable, Sendable {
    public var enabled = false
    public var order: [AIAccount] = []
    public var limits = true
    public var outages = false
    public var paid = false
    public init() {}

    public mutating func add(_ mode: AIAccount) {
      guard !order.contains(mode) else { return }
      order.append(mode)
      if mode.billed { paid = false }
    }

    public func issue(selected: AIAccount?, ready: [AIAccount]) -> String? {
      guard let selected else { return String(localized: "Choose an account for all tasks first.") }
      guard order.contains(selected) else { return String(localized: "Include the active account.") }
      guard Set(order).count == order.count, order.count > 1 else { return String(localized: "Add at least two different accounts.") }
      guard order.allSatisfy(ready.contains) else { return String(localized: "Remove or reconnect unavailable accounts.") }
      guard limits || outages else { return String(localized: "Choose when to switch.") }
      guard paid || !order.contains(where: \.billed) else { return String(localized: "Allow API charges or remove the API keys.") }
      return nil
    }
  }

  public struct Status: Decodable, Sendable {
    public let ready: [AIAccount]
    public let selected: AIAccount?
    public let chat: AIAccount?
    public let circle: Circle?
    public let result: String?
  }
}

/// One session for one visit. The link's only purpose is its single-use fragment.
/// Every request goes through the paired device's backend, never to a supplied host.
@MainActor @Observable public final class AIAccountModel {
  public private(set) var status: AIAccount.Status?
  public private(set) var code: String?
  public private(set) var error: String?
  public private(set) var working = false
  public private(set) var connecting = false
  public private(set) var switchingTo: AIAccount?
  @ObservationIgnored private let backend: SectionsBackend
  @ObservationIgnored private var ticket: String?
  public init(backend: SectionsBackend) { self.backend = backend }

  private struct Reply: Decodable {
    let error, ticket, busy, code: String?
    let target: AIAccount?
  }

  enum Action: String, Encodable { case open, status, use, connect, circle }
  struct Request: Encodable {
    let action: Action
    let ticket: String
    var mode: AIAccount?
    var circle: AIAccount.Circle?
  }

  private func send(_ request: Request) async throws -> Data {
    try await backend.sectionsData("POST", "api/v1/connect/ai", query: [], body: JSONEncoder().encode(request))
  }

  static func valid(_ value: String?) -> String? {
    guard let value, value.utf8.count == 43,
          value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
    return value
  }

  public func open() async { await run(.open) }
  public func connect() async { await run(.connect) }
  public func use(_ account: AIAccount) async {
    guard let status, status.ready.contains(account), status.selected != account else { return }
    await run(.use, mode: account)
  }
  public func save(_ circle: AIAccount.Circle) async {
    guard let status, !circle.enabled || circle.issue(selected: status.selected, ready: status.ready) == nil else { return }
    await run(.circle, circle: circle)
  }

  private func run(_ action: Action, mode: AIAccount? = nil, circle: AIAccount.Circle? = nil) async {
    guard !working else { return }
    working = true
    connecting = action == .connect
    switchingTo = mode
    error = nil
    defer { working = false; code = nil; connecting = false; switchingTo = nil }
    do {
      let decoder = JSONDecoder()
      if action == .open {
        ticket = nil
        let ext = try await backend.extensionDetail(AIAccount.controlID)
        guard ext.id == AIAccount.controlID, let url = ext.link?.url, url.path.hasSuffix("/api/v1/connect/ai"),
              let entry = Self.valid(url.fragment) else { throw URLError(.badServerResponse) }
        let data = try await send(Request(action: .open, ticket: entry))
        ticket = Self.valid(try decoder.decode(Reply.self, from: data).ticket)
      }
      guard let ticket else { throw URLError(.badServerResponse) }
      var request = Request(action: action == .open ? .status : action, ticket: ticket, mode: mode, circle: circle)
      var retries = 0
      while !Task.isCancelled {
        let data: Data
        do {
          data = try await send(request)
          retries = 0
        } catch {
          // A switch can restart the gateway. Never repeat a mutation.
          guard retries < 20, request.action == .status || request.action == .use else { throw error }
          retries += 1
          request = Request(action: .status, ticket: ticket)
          try await Task.sleep(for: .seconds(3))
          continue
        }
        let reply = try decoder.decode(Reply.self, from: data)
        guard reply.error == nil else { throw URLError(.badServerResponse) }
        if let busy = reply.busy {
          if busy == "use" {
            // Older servers only return busy. Keep the last confirmed list and our request until verified.
            switchingTo = reply.target ?? switchingTo
            if let snapshot = try? decoder.decode(AIAccount.Status.self, from: data) { status = snapshot }
          }
          connecting = busy == "connect"
          code = reply.code
          request = Request(action: .status, ticket: ticket)
          try await Task.sleep(for: .milliseconds(2500))
          continue
        }
        status = try decoder.decode(AIAccount.Status.self, from: data)
        if status?.result == "failed" || (action == .use && status?.selected != mode)
            || (action == .circle && status?.circle != circle) {
          error = String(localized: "Couldn’t confirm the change. Check the current account before trying again.")
        }
        return
      }
    } catch {
      self.error = String(localized: "Couldn’t check your account. Refresh to see the latest settings.")
    }
  }
}
