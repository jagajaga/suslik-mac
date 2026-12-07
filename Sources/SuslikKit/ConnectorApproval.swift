import Foundation
import Observation

// feature: connect.list
/// His own connectors (spec §5): the assistant drafts a definition for a service the catalog does not have, the server
/// checks it and keeps it as a proposal, and nothing runs until he approves it with this Mac's key (a signed
/// `connector.approve`, the same key and Touch ID as Settings ▸ Secrets). What the sheet shows of it is the server's
/// summary, built from the definition itself, never words the assistant wrote. A token it needs is typed here, in a
/// secure field, sent once inside the signed change and never kept: it never passes through the chat.

/// What a connector does, in the server's plain words (`summary` of a proposal, and of a connector).
public struct ConnectorSummary: Hashable, Sendable {
  /// "Weight measurements from api.withings.net".
  public var fetches: [String]
  /// Every host it may reach.
  public var domains: [String]
  /// "Every 6 hours".
  public var every: String
  /// "Each weigh-in becomes a memory episode; a weekly summary".
  public var stores: [String]
  /// "Your Withings token".
  public var needs: [String]
  /// It comes with a script of this many lines (nil: none).
  public var scriptLines: Int?
  /// A server that sends its summary as plain lines.
  public var lines: [String]

  public init(fetches: [String] = [], domains: [String] = [], every: String = "", stores: [String] = [], needs: [String] = [],
              scriptLines: Int? = nil, lines: [String] = []) {
    self.fetches = fetches; self.domains = domains; self.every = every; self.stores = stores; self.needs = needs
    self.scriptLines = scriptLines; self.lines = lines
  }

  init?(_ j: J) {
    if j.v is [Any] {
      let lines = j.strings
      guard !lines.isEmpty else { return nil }
      self.init(lines: lines)
      return
    }
    guard j.v is [String: Any] else { return nil }
    // A need may come as its words or as {label}.
    let needs = j["needs"].array.compactMap { $0.str ?? $0["label"].str }
    self.init(fetches: j["fetches"].strings, domains: j["domains"].strings, every: j["every"].string, stores: j["stores"].strings,
              needs: needs, scriptLines: j["script"]["lines"].int.map { max(0, $0) }, lines: j["lines"].strings)
  }

  public var isEmpty: Bool { fetches.isEmpty && domains.isEmpty && every.isEmpty && stores.isEmpty && needs.isEmpty && scriptLines == nil && lines.isEmpty }
}

/// A connector proposed for his approval (`GET /api/v1/connect/proposals/:id`).
public struct ConnectorProposal: Hashable, Sendable, Identifiable {
  /// One of `more.proposals`: what Settings ▸ Connections lists until he answers it.
  public struct Pending: Hashable, Sendable, Identifiable {
    /// new: a connector he does not have; update: a change to one he has (the running version stays until approved).
    public enum State: String, Sendable { case new, update }
    public var id: String
    public var title: String
    public var state: State
    public var at: TimeInterval?
    /// An add-on's proposal (`kind: "addon"`), listed with his add-ons.
    public var addon: Bool
    public init(id: String, title: String, state: State = .new, at: TimeInterval? = nil, addon: Bool = false) {
      self.id = id; self.title = title; self.state = state; self.at = at; self.addon = addon
    }
    init?(_ j: J) {
      guard let id = j["id"].str else { return nil }
      self.init(id: id, title: j["title"].str ?? id, state: State(rawValue: j["state"].string) ?? .new, at: j["at"].double, addon: j["kind"].string == "addon")
    }
  }

  public var id: String
  /// What Approve signs: the server activates only what has this digest, so a proposal changed after he read it
  /// cannot be approved with this signature.
  public var digest: String
  public var title: String
  public var summary: ConnectorSummary
  /// The definition as the server keeps it, pretty-printed for "View Definition".
  public var definition: String
  /// Its script, when it has one.
  public var transform: String?
  /// The token field its sign-in needs (its definition's `token` auth), typed here and sent inside the signed change.
  public var tokenField: MoreConnector.Field?
  /// An add-on's part of the sheet (ConnectAddons.swift); nil for a connector, and from an older server.
  public var addon: AddonReview?

  public init(id: String, digest: String, title: String, summary: ConnectorSummary = ConnectorSummary(), definition: String = "",
              transform: String? = nil, tokenField: MoreConnector.Field? = nil, addon: AddonReview? = nil) {
    self.id = id; self.digest = digest; self.title = title; self.summary = summary; self.definition = definition; self.transform = transform
    self.tokenField = tokenField; self.addon = addon
  }

  public static func parse(_ d: Data) throws -> ConnectorProposal {
    let j = try J.parse(d)
    guard let id = j["id"].str, let digest = j["digest"].str else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    let def = j["definition"]
    // The definition may come as an object or as its text.
    let text: String = {
      if let o = def.v, JSONSerialization.isValidJSONObject(o),
         let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
        return String(decoding: d, as: UTF8.self)
      }
      return def.string
    }()
    let defJ = def.v is String ? ((try? J.parse(Data(def.string.utf8))) ?? J(nil)) : def
    let token = defJ["auth"].array.first { $0["kind"].string == "token" }.map { a in
      MoreConnector.Auth.tokenField(label: a["field"]["label"].string, pattern: a["field"]["pattern"].string,
                                    placeholder: a["field"]["placeholder"].string, hint: a["field"]["hint"].string)
    }
    return ConnectorProposal(id: id, digest: digest, title: j["title"].str ?? defJ["title"].str ?? id,
                             summary: ConnectorSummary(j["summary"]) ?? ConnectorSummary(), definition: text,
                             transform: j["transform"].str, tokenField: token, addon: AddonReview(j["addon"]))
  }
}

// MARK: - Signed changes of his connectors

/// A signed change of his connectors (approve, turn on, delete) with this Mac's key, and the one step it may need
/// first: a Mac not set up for changes is set up with his authenticator's code, then the change goes on.
@MainActor @Observable
public final class ConnectorChanges {
  public enum Step: Sendable { case ready, setUpMac }
  public enum Problem: Equatable, Sendable {
    case notConfirmed
    case refused(String)
    /// The connector changed since he read it (409 or code stale): read it again.
    case stale(String)
    /// Nothing was applied (code mismatch or lost): sign again.
    case signAgain(String)
  }

  public private(set) var step: Step = .ready
  public private(set) var working = false
  public private(set) var problem: Problem?
  @ObservationIgnored public let secrets: SecretsModel
  /// The demo sets itself up with its own code.
  @ObservationIgnored let demoSetUpCode: String?
  /// The change waiting for this Mac to be set up (a token in it is dropped with `close`).
  @ObservationIgnored private var pending: SecretChange?

  public init(secrets: SecretsModel, demoSetUpCode: String? = nil) { self.secrets = secrets; self.demoSetUpCode = demoSetUpCode }

  /// Sends [change] after his confirmation; true when the server took it.
  @discardableResult
  public func send(_ change: SecretChange) async -> Bool {
    problem = nil
    working = true
    defer { working = false }
    if secrets.overview == nil { await secrets.load() }
    if !secrets.enrolled, let code = demoSetUpCode { _ = await secrets.enroll(code: code, name: "Mac · demo", reason: "") }
    guard secrets.enrolled else { pending = change; step = .setUpMac; return false }
    switch await secrets.send(change) {
    case .done:
      pending = nil
      return true
    case .cancelled:
      problem = .notConfirmed
    case .refused:
      if secrets.wantsEnrollment {
        secrets.wantsEnrollment = false
        pending = change
        step = .setUpMac
      } else {
        problem = Self.problem(secrets.status)
      }
    }
    return false
  }

  /// A refusal as the sheet acts on it: stale (read it again), mismatch or lost (sign again), or the server's words.
  static func problem(_ s: SecretsModel.Status?) -> Problem {
    let m = s?.message ?? ""
    switch s?.code {
    case "stale": return .stale(m)
    case "mismatch", "lost": return .signAgain(m)
    default: return .refused(m)
    }
  }

  /// Sets this Mac up with his authenticator's code, then sends the change that waited for it.
  @discardableResult
  public func setUpMac(code: String, name: String) async -> Bool {
    guard step == .setUpMac, !working else { return false }
    problem = nil
    working = true
    let outcome = await secrets.enroll(code: code, name: name, reason: String(localized: "set up this Mac for changes to your secrets"))
    working = false
    guard outcome == .done, secrets.enrolled else {
      problem = outcome == .cancelled ? .notConfirmed : Self.problem(secrets.status)
      return false
    }
    step = .ready
    guard let c = pending else { return false }
    return await send(c)
  }

  /// The sheet went away: a change waiting (and a token in it) is dropped.
  public func close() { pending = nil; step = .ready; problem = nil }

  // The changes, as the server takes them (docs/API.md "Changing: signed requests").

  public static func approve(_ p: ConnectorProposal, secret: String?) -> SecretChange {
    var args: [String: any Sendable] = ["id": p.id, "digest": p.digest]
    // The token goes beside the signed payload; the payload holds only its hash (lowercase hex SHA-256 of its UTF-8
    // bytes). Without a token, neither goes.
    var token: String?
    if let secret, !secret.isEmpty {
      args["secretHash"] = SecretChange.hash(secret)
      token = secret
    }
    return SecretChange("connector.approve", args, reason: String(localized: "approve the connector \(p.title)"), secret: token)
  }

  public static func turnOn(_ c: MoreConnector) -> SecretChange {
    SecretChange("connector.on", ["id": c.id, "digest": c.digest], reason: String(localized: "turn on the connector \(c.title)"))
  }

  /// [forget]: its memory goes too; otherwise what it put into memory stays.
  public static func delete(_ c: MoreConnector, forget: Bool) -> SecretChange {
    SecretChange("connector.delete", ["id": c.id, "data": forget ? "forget" : "keep"], reason: String(localized: "delete the connector \(c.title)"))
  }
}

/// The approval sheet's state: the proposal as the server summarises it, Approve (signed, with the token it needs)
/// and Reject.
@MainActor @Observable
public final class ConnectorApproval {
  public let id: String
  public private(set) var proposal: ConnectorProposal?
  /// Why it could not be read (gone: answered elsewhere, or expired).
  public private(set) var loadProblem: String?
  public private(set) var rejecting = false
  public private(set) var rejectProblem: String?
  public let changes: ConnectorChanges
  @ObservationIgnored public let connections: ConnectionsModel

  public init(id: String, connections: ConnectionsModel, changes: ConnectorChanges) {
    self.id = id; self.connections = connections; self.changes = changes
  }

  public func load() async {
    do {
      proposal = try await connections.backend.connectorProposal(id)
      loadProblem = nil
    } catch {
      loadProblem = ConnectProblem(error).message
    }
  }

  /// Ready to approve: read, nothing under way, and the token typed when it needs one.
  public func canApprove(token: String) -> Bool {
    guard let p = proposal, !changes.working, !rejecting else { return false }
    // An add-on: only once the server's check passed (or a recipe of Suslik's runs it).
    if let a = p.addon, !a.approvable { return false }
    guard let f = p.tokenField else { return true }
    return f.check(token) == .ok
  }

  /// Approve: signed with this Mac's key; [token] goes inside the change once. True when the server took it.
  public func approve(token: String) async -> Bool {
    guard let p = proposal else { return false }
    let secret = p.tokenField == nil ? nil : MoreConnector.Field.value(token)
    let ok = await changes.send(ConnectorChanges.approve(p, secret: secret))
    if ok { await connections.load() }
    // Changed since he read it: read it again (its new digest and summary) before he asks again.
    else if case .stale? = changes.problem { await load() }
    return ok
  }

  /// This Mac set up with his authenticator's code, then the approval that waited for it.
  public func setUpMac(code: String, name: String) async -> Bool {
    let ok = await changes.setUpMac(code: code, name: name)
    if ok { await connections.load() }
    return ok
  }

  /// Reject: the proposal goes; nothing ran.
  public func reject() async -> Bool {
    rejecting = true
    rejectProblem = nil
    defer { rejecting = false }
    do {
      try await connections.backend.rejectConnectorProposal(id)
      await connections.load()
      return true
    } catch {
      rejectProblem = ConnectProblem(error).message
      return false
    }
  }
}
