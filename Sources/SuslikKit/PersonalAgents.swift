import Foundation

public struct PersonalAgent: Decodable, Identifiable, Sendable {
  public struct Schedule: Decodable, Sendable {
    public struct Hours: Decodable, Sendable { public let from, to: String }
    public let everyMinutes: Int
    public let activeHours: Hours?
    public let timeZone: String?
    public let days: [String]?
  }
  public struct Ends: Decodable, Sendable { public let date, condition: String? }
  public struct Source: Decodable, Sendable { public let label: String }
  public struct Counts: Decodable, Sendable { public let new, items, runs: Int? }
  public struct Budget: Decodable, Sendable {
    public let currency: String
    public let spentTotal, spentToday: Double
    public let total, perDay: Double?
  }
  public struct Field: Decodable, Sendable {
    public let key, label: String
    public let unit: String?
  }
  public struct Layout: Decodable, Sendable, Identifiable {
    public struct Series: Decodable, Sendable { public let field: String }
    public struct Limit: Decodable, Sendable { public let value: Double }
    public let id, type: String
    public let titleField, primaryField, subtitleField, title, doneStatus: String?
    public let series: [Series]?
    public let metaFields, columns: [String]?
    public let threshold: Limit?
  }
  public struct Action: Decodable, Identifiable, Sendable {
    public struct Payload: Decodable, Sendable {
      public let open, setStatus: String?
      public let ask, compare: Bool?
    }
    public let id, label, kind: String
    public let payload: Payload?

    // The server resolves the destination status from the action ID.
    public func lookCommand(item: String) -> [String: String]? {
      guard kind == "look", payload?.setStatus != nil else { return nil }
      return ["item": item, "action": id]
    }
  }
  public let id, title, emoji, goal, state: String
  public let pauseReason: String?
  public let chatId: Int64?
  public var askChatID: Int64? { state == "draft" ? nil : chatId }
  public let nextRunAt, createdAt: Double?
  public var canEditTask: Bool { state == "draft" || onIndex }
  public var onIndex: Bool { state == "running" || state == "paused" }
  public var frequency: String {
    let n = schedule.everyMinutes
    switch n {
    case 60: return "Hourly"
    case 1440: return "Daily"
    case 10080: return "Weekly"
    default:
      if n.isMultiple(of: 1440) { return String(localized: "Every \(n / 1440) days") }
      if n.isMultiple(of: 60) { return String(localized: "Every \(n / 60) hours") }
      return "Every \(n) min"
    }
  }
  public let counts: Counts?
  public let ends: Ends?
  public let sources: [Source]?
  public let schedule: Schedule
  public let budget: Budget
  public let fields: [Field]
  public let layouts: [Layout]
  public let actions: [Action]?
  public let permissions: [String]
}

public struct AgentResults: Decodable, Sendable {
  public struct Location: Hashable, Sendable {
    public let latitude, longitude: Double
    public let label: String
  }

  public struct Value: Decodable, Sendable {
    public let location: Location?
    public let display: String
    private let needsUnit: Bool
    public func formatted(for field: PersonalAgent.Field?) -> String {
      guard needsUnit, let unit = field?.unit, !unit.isEmpty else { return display }
      return display + " " + unit
    }
    public let link: URL?
    public let images: [CardMedia]
    private enum Keys: CodingKey { case type, value, amount, currency, period, unit, label, url, urls, lat, lon }
    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: Keys.self)
      func string(_ k: Keys) -> String? { try? c.decode(String.self, forKey: k) }
      func number(_ k: Keys) -> Double? { try? c.decode(Double.self, forKey: k) }
      let unit = string(.unit).flatMap { $0.isEmpty ? nil : $0 }
      needsUnit = string(.type) == "number" && unit == nil
      images = string(.type) == "image"
        ? ((try? c.decode([String].self, forKey: .urls)) ?? []).prefix(20).compactMap { CardMedia(image: $0) }
        : []
      let raw = string(.url)
      link = raw.flatMap(AgentResults.webLink)
      if string(.type) == "geo", let lat = number(.lat), let lon = number(.lon),
         (-90...90).contains(lat), (-180...180).contains(lon) {
        let label = string(.label)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        display = label.isEmpty ? "\(lat), \(lon)" : label
        location = Location(latitude: lat, longitude: lon, label: display)
        return
      }
      location = nil
      if let amount = number(.amount), let code = string(.currency) {
        let money = amount.formatted(.currency(code: code))
        if let period = string(.period), ["day", "week", "month", "year"].contains(period) {
          display = money + " / " + period
        } else { display = money }
      } else if let value = number(.value) {
        display = value.formatted() + (unit.map { " " + $0 } ?? "")
      } else {
        display = string(.label) ?? string(.value) ?? link?.host ?? "—"
      }
    }
  }
  public static func webLink(_ raw: String) -> URL? {
    guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil,
          url.user == nil, url.password == nil else { return nil }
    return url
  }
  public struct Item: Decodable, Identifiable, Sendable {
    public struct Point: Decodable, Sendable { public let ts, value: Double }
    public struct Change: Decodable, Sendable { public let text: String? }
    public let id, status: String
    public let layout: String?
    public let unread, match: Bool?
    public var rejected: Bool { status == "rejected" }
    public func display(_ key: String, in agent: PersonalAgent) -> String? {
      fields[key]?.formatted(for: agent.fields.first { $0.key == key })
    }
    public let fields: [String: Value]
    public var locations: [Location] {
      var seen = Set<Location>()
      return fields.keys.sorted().compactMap { fields[$0]?.location }.filter { seen.insert($0).inserted }
    }
    public let media: CardGallery?
    public func gallery(_ agent: PersonalAgent) -> [CardMedia] {
      var seen = Set<URL>()
      let photos = agent.fields.flatMap { fields[$0.key]?.images ?? [] }
      return Array(((media?.items ?? []) + photos).filter { seen.insert($0.url).inserted }.prefix(20))
    }
    public let actions: [PersonalAgent.Action]
    public let points: [String: [Point]]?
    public let history: [Change]
  }
  public struct Run: Decodable, Identifiable, Sendable {
    public struct Step: Decodable, Sendable {
      public let id: Int?
      public let text: String
      public let ts: Double
      public let kind, ruleId, link, screenshot, itemId: String?
    }
    public let id, summary, status: String
    public let startedAt: Double?
    public let steps: [Step]?
  }
  public struct Worker: Decodable, Identifiable, Sendable {
    public struct Step: Decodable, Sendable { public let label: String }
    public let id, status: String
    public let title, parentId: String?
    public let stepCount: Int?
    public let startedAt, endedAt: Double?
    public let step: Step?
  }
  public struct Branch: Identifiable, Sendable {
    public let worker: Worker
    public let depth: Int
    public var id: String { worker.id }
  }
  public let workers: [Worker]?
  public let revisions: [PersonalAgent]?
  public let currentId: String?
  public let agent: PersonalAgent
  public var isEarlier: Bool { currentId.map { $0 != agent.id } ?? false }

  /// The server supplies chat workers independently of runs. Only parent IDs establish branches.
  public var branches: [Branch] {
    let rows = workers ?? []
    let ids = Set(rows.map(\.id))
    let children = Dictionary(grouping: rows, by: \.parentId)
    let roots = rows.filter { !ids.contains($0.parentId ?? "") }
    var visited = Set<String>()
    var result: [Branch] = []
    // Keep orphaned workers visible, and do not loop on malformed parent links.
    for root in roots + rows where !visited.contains(root.id) {
      var pending = [(root, 0)]
      while let (worker, depth) = pending.popLast() {
        guard visited.insert(worker.id).inserted else { continue }
        result.append(Branch(worker: worker, depth: depth))
        for child in (children[worker.id] ?? []).reversed() { pending.append((child, depth + 1)) }
      }
    }
    return result
  }
  public let runs: [Run]?
  public let items: [Item]?
  public var activeItems: [Item] { (items ?? []).filter { !$0.rejected } }
  public var rejectedItems: [Item] { (items ?? []).filter(\.rejected) }
}

extension GatewayClient {
  public func personalAgents() async throws -> [PersonalAgent] {
    try decode([PersonalAgent].self, try await call(try request("api/v1/agents")), key: "agents")
  }

  public enum AgentCommand: String, Sendable { case start, pause, resume, stop, run, action, undo, edit, read }

  private func agentPath(_ id: String) throws -> String {
    guard id != ".", id != "..", id.wholeMatch(of: /[a-zA-Z0-9._:@-]{1,64}/) != nil else {
      throw GatewayError(status: 400, message: "Invalid agent ID")
    }
    return "api/v1/agents/" + id
  }

  public func agentResults(_ id: String, command: AgentCommand? = nil,
                           body: [String: String] = [:]) async throws -> AgentResults {
    let path = try agentPath(id)
    let r = try command.map { try request(path + "/" + $0.rawValue, method: "POST", json: body) } ?? request(path, query: [URLQueryItem(name: "includeRevisions", value: "1")])
    return try decode(AgentResults.self, try await call(r))
  }

  public func editAgentTask(_ id: String, goal: String, expectedGoal: String) async throws -> AgentResults {
    try await agentResults(id, command: .edit, body: ["goal": goal, "expectedGoal": expectedGoal])
  }

  public func deleteAgent(_ id: String) async throws {
    struct Receipt: Decodable { let ok: Bool }
    let post = try request(agentPath(id) + "/delete", method: "POST", json: ["confirm": true])
    do {
      guard try decode(Receipt.self, await call(post)).ok else {
        throw GatewayError(status: 200, message: "The agent could not be deleted. Try again.")
      }
    } catch let error as GatewayError where error.status == 404 {
      // Older gateways can lack the delete route. Only remove a missing agent.
      guard let list = try? await personalAgents(), !list.contains(where: { $0.id == id }) else { throw error }
    }
  }

  public func watchAgent(_ id: String, after cursor: Int, refresh: @Sendable () async throws -> Void) async throws {
    var r = try request(agentPath(id) + "/stream")
    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    r.setValue(String(cursor), forHTTPHeaderField: "Last-Event-ID")
    let (bytes, response) = try await session.bytes(for: r)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    try await refresh()
    for try await line in bytes.lines where line.hasPrefix("data:") {
      try Task.checkCancellation()
      try await refresh()
    }
  }
}
