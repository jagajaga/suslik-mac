import CirclesCore
import Foundation
import Observation

/// What desk-gate said to a narrowing posted straight to it: `confirmed` (it took it: 202 with how many it applied), or
/// `later` (no answer, or any other one: a refusal there reads like every refusal, so it is tried again).
public enum DirectAnswer: Equatable, Sendable { case confirmed, later }

/// One signed narrowing (Stop all, a revoke, a switch off, an undo, `heads.min`) on its way to desk-gate by the direct
/// path (spec §8.2 "The narrowing path"), beside the same envelope's way through the gateway. Each path is tried on its
/// own until it confirms, so a dead or hijacked gateway cannot hold a stop back, and the screen says which one has it.
public struct Narrowing: Codable, Equatable, Sendable, Identifiable {
  public enum Gateway: String, Codable, Sendable { case waiting, confirmed, refused }

  /// The gateway write's id (SignedWrite), which settles `gateway`.
  public var id: String
  public var op: String
  public var target: String
  /// The signed envelope as it is posted.
  public var wire: Data
  public var at: Date
  public var gateway: Gateway
  /// The hosts that took this very envelope.
  public var took: Set<String> = []
  /// Whether the asker page has the change, in this envelope or an earlier signature of it: said only by the first host
  /// this device learned, as a later one may be a hijacked gateway's own.
  public var direct = false
  public var tries = 0
  public var next = Date.distantPast

  public var confirmed: Bool { direct || gateway == .confirmed }
  /// The asker page has it and the server does not: stopped there, not in what the server itself does.
  public var serverRefused: Bool { direct && gateway == .refused }
}

/// The narrowings of one account, kept in its folder, with the asker hosts this device knows.
@MainActor @Observable
public final class Narrowings {
  public private(set) var items: [Narrowing] = []
  /// The asker page's hosts, in the order this device learned them. A host the gateway names later is added, never put in
  /// the first one's place: a hijacked gateway could otherwise send a stop to a host of its own.
  public private(set) var hosts: [String] = []
  /// The leaf hash of every Stop all a host took from this device. The asker page holds a stop by that hash until a lift
  /// names it, also one the server never recorded, or recorded signed again (CirclesModel.stopsToLift).
  public private(set) var stops: [String] = []
  @ObservationIgnored private let url: URL?
  @ObservationIgnored private var closed = false
  @ObservationIgnored private var running: Set<String> = []
  /// Being tried when `tryNow` came: that try began before the network was back, so its failure earns no wait.
  @ObservationIgnored private var hurried: Set<String> = []
  nonisolated static let maxHosts = 4
  /// How long the direct path is tried once the gateway has the change; with neither path confirmed, for as long as it takes.
  nonisolated static let keepFor: TimeInterval = 7 * 86_400
  /// An approver change is taken only within 30 s of its signing (frontdesk/chains.py APPROVER_SKEW_MS), so a later try
  /// could only be refused.
  nonisolated static let approverFor: TimeInterval = 30

  private struct Kept: Codable { var items: [Narrowing]; var hosts: [String]; var stops: [String]? }

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let k = try? JSONDecoder().decode(Kept.self, from: d) {
      hosts = k.hosts.filter(Self.isReal)
      stops = k.stops ?? []
      // one that both paths have was shown before the app closed; one the server refused stays until he dismisses it
      items = k.items.filter { !($0.direct && $0.gateway == .confirmed) }
      tryNow()
    }
  }

  public func close() { closed = true }

  /// A host name and nothing else: no port, path, user or other scheme can ride in on it.
  nonisolated static func isHost(_ h: String) -> Bool {
    h.count <= 253 && h.contains(".") && h.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
  }

  /// A server whose asker page has no address yet names a placeholder under `.invalid` (RFC 2606: no such host can be).
  /// Learned first, it would hold the first place for good, and no stop would ever count as confirmed by the page.
  nonisolated static func isReal(_ h: String) -> Bool { h.lowercased().split(separator: ".").last != "invalid" }

  /// A host the gateway names: added once.
  public func learn(_ host: String?) {
    guard let host, Self.isHost(host), Self.isReal(host), !hosts.contains(host) else { return }
    hosts.append(host)
    if hosts.count > Self.maxHosts { hosts.remove(at: 1) }
    save()
  }

  public func add(_ n: Narrowing) {
    // only the newest floor matters
    if n.op == "heads.min" { items.removeAll { $0.op == "heads.min" } }
    items.append(n)
    save()
  }

  /// The change signed again (a `clock`, `heads` or `stale` refusal): the new envelope goes out on this path too, to the
  /// hosts that did not take the first one. A host that has it already stopped, and would only hold it twice.
  public func resigned(_ id: String, as newID: String, wire: Data) {
    change(id) { $0.id = newID; $0.wire = wire; $0.tries = 0; $0.next = .distantPast; $0.gateway = .waiting }
  }

  public func gateway(_ id: String, _ g: Narrowing.Gateway) { change(id) { $0.gateway = g } }

  /// The Stop all leaves of the envelope [wire], by hash.
  nonisolated static func stopLeaves(_ wire: Data) -> [String] {
    guard let v = try? Value.parse(json: wire), let s = try? Envelope.Signed(wire: v) else { return [] }
    return s.leaves.map(\.leaf).filter { $0["op"]?.string == "stop.all" }.compactMap { try? Bytes.hex(Envelope.leafHash($0)) }
  }

  /// His stops are lifted: the rows that said which path had them are over.
  func stopsLifted() {
    items.removeAll { $0.op == "stop.all" && $0.gateway != .waiting }
    save()
  }

  public func dismiss(_ id: String) {
    items.removeAll { $0.id == id }
    save()
  }

  /// Posts every narrowing that is due to each host that has not taken it yet, all at once; returns when those tries
  /// ended. [now]: one that failed is tried again after 5 s, then twice as long each time, up to 5 minutes.
  public func drain(_ post: @escaping @Sendable (String, Data) async -> DirectAnswer, now: Date = Date()) async {
    expire(now)
    // an approver change the server has is settled once its 30 s are over: the asker page reads it from the chain, and
    // refuses the copy (`unknown_key`) from the moment it has
    let due = items.filter { n in
      n.next <= now && !running.contains(n.id) && hosts.contains { !n.took.contains($0) }
        && !(n.op.hasPrefix("approver.") && now.timeIntervalSince(n.at) > Self.approverFor)
    }
    guard !closed, !due.isEmpty else { return }
    let ids = Set(due.map(\.id))
    running.formUnion(ids)
    let hosts = hosts
    await withTaskGroup(of: (Narrowing, String, DirectAnswer).self) { g in
      for n in due { for h in hosts where !n.took.contains(h) { g.addTask { (n, h, await post(h, n.wire)) } } }
      for await (n, host, answer) in g where answer == .confirmed {
        for s in Self.stopLeaves(n.wire) where !stops.contains(s) { stops.append(s) }
        change(n.id) { $0.took.insert(host); if host == hosts.first { $0.direct = true } }
        save()
      }
    }
    for n in due {
      change(n.id) {
        guard !$0.took.isSuperset(of: hosts) else { return }
        $0.tries += 1
        $0.next = hurried.contains(n.id) ? .distantPast : now.addingTimeInterval(min(300, 5 * pow(2, Double(min($0.tries - 1, 10)))))
      }
    }
    let again = !hurried.isDisjoint(with: ids)
    hurried.subtract(ids)
    running.subtract(ids)
    if again { await drain(post, now: now) }
  }

  /// The app was opened, or the network is back: the long waits a dead network earned do not hold these up any more.
  public func tryNow() {
    for i in items.indices { items[i].next = .distantPast }
    hurried.formUnion(running)
  }

  private func expire(_ now: Date) {
    let before = items.count
    items.removeAll { n in
      let age = now.timeIntervalSince(n.at)
      if n.op.hasPrefix("approver."), !n.confirmed { return age > Self.approverFor }
      return age > Self.keepFor && n.confirmed
    }
    if items.count != before { save() }
  }

  private func change(_ id: String, _ f: (inout Narrowing) -> Void) {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return }
    f(&items[i])
    save()
  }

  private func save() {
    guard let url, !closed else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let d = try? JSONEncoder().encode(Kept(items: items, hosts: hosts, stops: stops)) { try? d.write(to: url, options: [.atomic, .completeFileProtection]) }
  }
}
