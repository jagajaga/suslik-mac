import CirclesCore
import Foundation
import Observation

/// Connected Susliks (circles phase 4, docs/CIRCLES.md §9.2, §10.4, §15.1): pairing with another owner's Suslik, the
/// safety number, asking their Suslik, and Asks ▸ Asked by me. Mac and iPhone alike.
///
/// Thin and offline-first: the peers list and Asked by me open from what this device kept (ResponseCache, through
/// Freshness) and say how old they are; every write is one envelope the owner signs here with his approver key, and
/// needs the server there and then (it says so, and nothing is queued). The safety number is worked out here from both
/// roots, after checking each against its fingerprint and our own against the chains' `root.pin`; the server's
/// `groups` are never read. What a peer sends (its endpoint, an answer, a card's data) is shown as data, never acted on.
@MainActor @Observable
public final class PeersModel {
  /// One connected Suslik, as `GET /api/v1/peers` lists it (one row per Suslik: a peer in several groups is listed once).
  public struct Peer: Identifiable, Equatable, Sendable {
    public var fp: String
    public var endpoint: String
    public var verified: Bool
    public var blocked: Bool
    /// Epoch seconds.
    public var pairedAt: Int64
    public var group: String?
    /// Whether this Suslik is its group's hub (nil: no group).
    public var hub: Bool?
    /// The group's state: active, receive_only, quarantined, alert, closed (nil: none).
    public var state: String?
    /// The person this Suslik is bound to (asker.peer), nil until the owner says whose it is.
    public var person: String?
    public var asker: String?
    public var id: String { fp }

    init?(_ v: Value) {
      guard let fp = v["fp"]?.string, Safety.isFingerprint(fp) else { return nil }
      self.fp = fp
      endpoint = v["endpoint"]?.string ?? ""
      verified = v["verified"]?.bool ?? false
      blocked = v["blocked"]?.bool ?? false
      pairedAt = v["paired_at"]?.int ?? 0
      group = v["group"]?.string
      hub = v["hub"]?.bool
      state = v["state"]?.string
      person = v["person"]?.string
      asker = v["asker"]?.string
    }

    /// The host of its federation endpoint: how a Suslik is told apart before it has a person.
    public var host: String { URL(string: endpoint)?.host() ?? "" }
    public var quarantined: Bool { state == "quarantined" }
  }

  /// One of federation's cards (`GET /api/v1/peers/cards`).
  public struct Card: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
      /// "New connected Suslik": leads to bind (Choose Who It Belongs To).
      case paired
      /// On the hub's side: a restored Suslik asks to rejoin; accept with peer.add after checking with its owner.
      case rejoin
      /// This Suslik was restored, or a group was quarantined: "Rejoin", with peer.rejoin per group.
      case restored, quarantined
      /// Informational, dismissable.
      case removed, epochMismatch, endpointMoved
      /// A kind this version does not know: shown generically, dismissable.
      case other

      /// Whether the card asks the owner to act (its button: Choose Who It Belongs To, Accept, Rejoin), so Connected
      /// Susliks' row counts it.
      public var asksToAct: Bool { [.paired, .rejoin, .restored, .quarantined].contains(self) }
    }
    public var id: String
    public var kind: Kind
    public var group: String?
    public var peer: String?
    /// Epoch seconds.
    public var at: Int64

    init?(_ v: Value) {
      guard let id = v["id"]?.string, !id.isEmpty else { return nil }
      self.id = id
      kind = switch v["kind"]?.string {
      case "paired": .paired
      case "rejoin": .rejoin
      case "restored": .restored
      case "quarantined": .quarantined
      case "removed": .removed
      case "epoch_mismatch": .epochMismatch
      case "endpoint.moved": .endpointMoved
      default: .other
      }
      group = v["group"]?.string
      peer = v["peer"]?.string.flatMap { Safety.isFingerprint($0) ? $0 : nil }
      at = v["at"]?.int ?? 0
    }
  }

  /// One of the owner's questions to another Suslik (Asks ▸ Asked by me).
  public struct OutgoingAsk: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case queued, waiting, answered, closed, unknown }
    public var id: String
    public var peer: String
    public var person: String?
    /// Epoch ms.
    public var sentAt: Int64
    /// Epoch s: when it leaves (the next delivery slot).
    public var sendAt: Int64?
    public var state: State
    /// Epoch ms.
    public var answeredAt: Int64?
    /// His own question, as he wrote it (nil once the server let its words expire).
    public var text: String?
    /// Their Suslik's answer: someone else's words, shown as they are, never acted on.
    public var answer: String?

    init?(_ v: Value) {
      guard let id = v["id"]?.string, let peer = v["peer"]?.string else { return nil }
      self.id = id
      self.peer = peer
      person = v["person"]?.string
      sentAt = v["sent_at"]?.int ?? 0
      sendAt = v["send_at"]?.int
      state = switch v["state"]?.string {
      case "queued": .queued
      case "waiting": .waiting
      case "answered": .answered
      case "closed": .closed
      default: .unknown
      }
      answeredAt = v["answered_at"]?.int
      text = v["text"]?.string
      answer = v["answer"]?.string
    }
  }

  /// The safety number of one pair, worked out here.
  public enum SafetyNumber: Equatable, Sendable {
    case loading
    /// The twelve groups, and the QR text both owners' QRs carry.
    case ready(groups: [String], qr: String, selfFP: String)
    /// A root that is not its fingerprint, or our own not the pinned one: nothing is shown and nothing can be verified.
    case mismatch
    /// No answer, and none kept.
    case unavailable
  }

  /// The invite this device made and shows (Connect a Suslik).
  public struct Invite: Equatable, Sendable {
    public var code: String
    public var link: URL
    /// Epoch seconds.
    public var expires: Int64
  }

  /// A write's outcome, for the sheet that made it.
  public struct Notice: Equatable, Sendable {
    public var text: String
    public var bad: Bool
    public var id = UUID()
  }

  @ObservationIgnored public let circles: CirclesModel
  var backend: SectionsBackend { circles.backend }
  /// The server this account signs in to (its origin), for the invite's landing link.
  @ObservationIgnored public var server: String

  /// Whether the server has Suslik-to-Suslik: nil until it answers, false on 404 / 403 / 501 (no entry shown).
  public private(set) var available: Bool?
  public private(set) var selfFP: String?
  public private(set) var peers: [Peer] = []
  public private(set) var cards: [Card] = []
  /// The one count of Connected Susliks' row (the Mac's Asks list), its badge and its line from the same numbers.
  public struct Tally: Equatable, Sendable {
    /// Connected Susliks, not blocked.
    public var connected: Int
    /// What waits for the owner: the cards at the top of the page that ask him to act (a new Suslik to name, one to
    /// let rejoin, a link to rejoin), each one he can see and answer there. An unverified Suslik is not counted: the
    /// page asks nothing of him about it (its row's shield says it), and a badge he could clear only by meeting its
    /// owner would never go out. Notices he only dismisses do not count either.
    public var waiting: Int
    /// Of [waiting], the new Susliks to name ("New connected Suslik").
    public var toName: Int
  }

  public var tally: Tally {
    let acting = cards.filter(\.kind.asksToAct)
    return Tally(connected: peers.filter { !$0.blocked }.count, waiting: acting.count,
                 toName: acting.filter { $0.kind == .paired }.count)
  }

  /// The row's badge: the n its line starts with.
  public var badge: Int { tally.waiting }

  /// The row's line: "2 waiting for you · 1 to name" (the breakdown a part of the n), "3 connected" once nothing
  /// waits, or nothing.
  public static func rowLine(_ t: Tally) -> String {
    if t.waiting > 0 {
      let first = String(localized: "\(t.waiting) waiting for you")
      return t.toName > 0 && t.toName < t.waiting ? first + " · " + String(localized: "\(t.toName) to name") : first
    }
    return t.connected > 0 ? String(localized: "\(t.connected) connected") : ""
  }

  public private(set) var asked: [OutgoingAsk] = []
  public private(set) var safety: [String: SafetyNumber] = [:]
  public private(set) var invite: Invite?
  public var notice: Notice?
  /// An invite opened from a link (`suslik://peer#…`, `https://<server>/peer#…`), waiting for Connected Susliks to ask
  /// whose it is.
  public var incoming: String?
  /// A write is on its way (its buttons wait).
  public private(set) var working = false
  public let peersFresh = Freshness()
  public let askedFresh = Freshness()

  public init(circles: CirclesModel, server: String) {
    self.circles = circles
    self.server = server
    peersFresh.keeps = circles.backend.keepsAnswers
    askedFresh.keeps = circles.backend.keepsAnswers
    // a server without Suslik-to-Suslik answers 404 (403, 501): no entry anywhere
    peersFresh.words = { [weak self] e in
      if let g = e as? GatewayError, [403, 404, 501].contains(g.status) { self?.available = false }
      return PlainReason.of(e)
    }
  }

  public func peer(_ fp: String) -> Peer? { peers.first { $0.fp == fp } }

  /// The person's name from the owner-signed chains, nil when the Suslik is not bound to anyone yet.
  public func personName(_ peer: Peer) -> String? { peer.person.map { circles.personName($0) } }

  /// The peers bound to [person] (the person page's "Ask their Suslik").
  public func peers(of person: String) -> [Peer] { peers.filter { $0.person == person && !$0.blocked } }

  // MARK: reading

  /// The peers and federation's cards. Shown from what this device kept first, then from the server.
  public func load() async {
    refreshRevocation()
    if circles.ledger.state == nil { await circles.loadLogs() }
    await peersFresh.load({ [backend] in
      let p = try Value.parse(json: try await backend.sectionsData("GET", "api/v1/peers", query: [], body: nil))
      let c = try? Value.parse(json: try await backend.sectionsData("GET", "api/v1/peers/cards", query: [], body: nil))
      return (p, c)
    }) { [weak self] (p: Value, c: Value?) in
      guard let self else { return }
      self.available = true
      self.take(peers: p, cards: c)
    }
  }

  /// Whether the server has peers at all (the entry in Settings): one read, kept like the list.
  public func probe() async {
    do {
      let p = try Value.parse(json: try await CacheRead.$mode.withValue(.fallBack) {
        try await backend.sectionsData("GET", "api/v1/peers", query: [], body: nil)
      })
      available = true
      take(peers: p, cards: nil)
    } catch let g as GatewayError where [403, 404, 501].contains(g.status) {
      available = false
    } catch {}
  }

  func take(peers p: Value, cards c: Value?) {
    selfFP = p["self"]?["fp"]?.string.flatMap { Safety.isFingerprint($0) ? $0 : nil }
    var seen: [String: Int] = [:]
    var list: [Peer] = []
    for raw in p["peers"]?.array ?? [] {
      guard let peer = Peer(raw), peer.fp != selfFP else { continue }
      if let i = seen[peer.fp] {
        // one row per Suslik: the group it is active in wins over a closed or quarantined one
        if list[i].state != "active", peer.state == "active" { list[i] = peer }
      } else {
        seen[peer.fp] = list.count
        list.append(peer)
      }
    }
    peers = list
    if revocationKept { keepEndpoints() }
    if let c { cards = (c["cards"]?.array ?? []).compactMap(Card.init) }
  }

  /// Asks ▸ Asked by me.
  public func loadAsked() async {
    await askedFresh.load({ [backend] in
      try Value.parse(json: try await backend.sectionsData("GET", "api/v1/asks/outgoing", query: [], body: nil))
    }) { [weak self] v in
      self?.asked = (v["asks"]?.array ?? []).compactMap(OutgoingAsk.init).sorted { $0.sentAt > $1.sentAt }
    }
  }

  /// The safety number with [fp], computed here once both roots check out.
  public func loadSafety(_ fp: String) async {
    if safety[fp] == nil { safety[fp] = .loading }
    if circles.ledger.state == nil { await circles.loadLogs() }
    do {
      let v = try Value.parse(json: try await CacheRead.$mode.withValue(.fallBack) {
        try await backend.sectionsData("GET", "api/v1/peers/\(fp)/safety", query: [], body: nil)
      })
      safety[fp] = Self.safetyNumber(v, peer: fp, pinned: pinnedRoot)
    } catch {
      if case .ready = safety[fp] {} else { safety[fp] = .unavailable }
    }
  }

  /// Our own root fingerprint as the owner pinned it in the askers chain (`root.pin`: obj is the fingerprint).
  public var pinnedRoot: String? {
    circles.ledger.records("askers", op: "root.pin").last?.obj
  }

  /// The number from a safety answer: both roots checked against their fingerprints, ours against [pinned], the
  /// peer's against the one asked for. The answer's own `groups` are never read.
  nonisolated static func safetyNumber(_ v: Value, peer: String, pinned: String?) -> SafetyNumber {
    guard v["version"]?.int == Int64(Safety.version),
      let sfp = v["self"]?["fp"]?.string, let sroot = v["self"]?["root"]?.string.flatMap({ try? Bytes.unb64u($0) }),
      let pfp = v["peer"]?["fp"]?.string, pfp == peer, let proot = v["peer"]?["root"]?.string.flatMap({ try? Bytes.unb64u($0) }),
      let groups = Safety.checked(selfRoot: sroot, selfFP: sfp, peerRoot: proot, peerFP: pfp, pinned: pinned)
    else { return .mismatch }
    return .ready(groups: groups, qr: Safety.qrText(sfp, pfp), selfFP: sfp)
  }

  // MARK: writing (one envelope each, signed here, needs the server)

  /// The leaf for [op] on [obj] in [chain], at the version the chains this device replayed hold.
  func leaf(_ chain: String, _ op: String, _ obj: String, _ body: Value) -> Value {
    Envelope.changeLeaf(chain: chain, op: op, obj: obj, baseVersion: circles.ledger.version(chain, obj), body: body)
  }

  /// "This needs your server": the server's words when it gave them, else the app's.
  var needsServer: String {
    let w = circles.needsServer
    return w.isEmpty ? String(localized: "This needs your server. Try again when you're online.") : w
  }

  /// Signs [leaves] (one confirmation, or none with [signer] already confirmed), sends `{signed, …extra}` to [path],
  /// and reads the chains again after. → the answer, or nil (the notice says why: offline, stale, refused).
  @discardableResult
  func write(op: String, leaves: [Value], content: [ContentRow] = [], method: String = "POST", path: String, extra: [String: Value] = [:],
             reason: String, signer: ApproverSigner? = nil) async -> (Value, ApproverSigner)? {
    guard circles.canApprove else { notice = Notice(text: circles.local("banner.not_approver"), bad: true); return nil }
    working = true
    defer { working = false }
    let signed: Envelope.Signed, s: ApproverSigner
    do { (signed, s) = try await circles.sign(op: op, leaves: leaves, reason: reason, signer: signer) }
    catch ApproverDevice.Failure.cancelled { return nil }
    catch { notice = Notice(text: PlainReason.of(error), bad: true); return nil }
    var wire = signed.wire.object ?? [:]
    if !content.isEmpty { wire["content"] = .object(Dictionary(uniqueKeysWithValues: content.map { ($0.hash, $0.row) })) }
    var body = extra
    body["signed"] = .object(wire)
    let w = SignedWrite(kind: .change, method: method, path: path, body: .object(body), target: op)
    switch await SignedQueue.send(w, backend) {
    case .done(let d):
      let v = (try? Value.parse(json: d)) ?? .null
      await circles.afterChange(v, signer: s)
      return (v, s)
    case .later:
      notice = Notice(text: needsServer, bad: true)
    case .again(let t, _):
      // stale: the chains moved on; read them again so the next tap signs against the newest
      await circles.loadLogs()
      notice = Notice(text: t, bad: true)
    case .refused(let t, _):
      notice = Notice(text: t, bad: true)
    }
    return nil
  }

  /// A person for a binding: an existing one, or a new one with the name he typed (person.name, its content row).
  public enum Whose: Equatable, Sendable {
    case person(String)
    case new(name: String)
  }

  func personLeaves(_ whose: Whose) -> (id: String, leaves: [Value], rows: [ContentRow]) {
    switch whose {
    case .person(let id): return (id, [], [])
    case .new(let name):
      let id = CircleID.make("pe_")
      let row = ContentRow(name.trimmingCharacters(in: .whitespacesAndNewlines))
      return (id, [leaf("changes", "person.name", "person:\(id)", ["person": .text(id), "name_sha": .text(row.hash)])], [row])
    }
  }

  /// "Connect a Suslik": a new invite (peer.invite), shown as a QR and a link on this owner's server.
  public func makeInvite() async {
    let nonce = Bytes.hex(Bytes.random(16))
    guard let (v, signer) = await write(op: "peer.invite", leaves: [leaf("changes", "peer.invite", "invite:\(nonce)", ["invite": .text(nonce)])],
                                        path: "api/v1/peers/invites", reason: connectReason),
      let code = v["code"]?.string, case .success = PeerInvite.read(code), let link = PeerInvite.landing(server: server, code: code)
                   ?? URL(string: "\(AppIdentity.current.linkScheme)://peer#\(code)")
    else { return }
    invite = Invite(code: code, link: link, expires: v["expires"]?.int ?? 0)
    // federation is on: keep the pre-signed revocation too, under the same confirmation
    refreshRevocation()
    if !revocationKept { await keepRevocation(signer: signer) }
  }

  public func forgetInvite() { invite = nil }

  /// The confirmation's words for connecting. While this device keeps no revocation, the same confirmation also signs
  /// peer.revocation (its own envelope, right after), and says so: one gesture, both named.
  var connectReason: String {
    refreshRevocation()
    return revocationKept ? String(localized: "Connect a Suslik")
      : String(localized: "Connect a Suslik, and keep a copy of your revocation on this device")
  }

  /// Accepting another owner's invite, once he said whose Suslik it is: one envelope with peer.accept {group, fp,
  /// person} and asker.peer {person, root: fp} (and person.name for a new person), posted with the code. → the peer's
  /// fingerprint, nil when it did not go through.
  @discardableResult
  public func accept(_ invite: PeerInvite, whose: Whose) async -> String? {
    if invite.fp == selfFP { notice = Notice(text: String(localized: "This is your own Suslik's invite."), bad: true); return nil }
    let (person, nameLeaves, rows) = personLeaves(whose)
    let asker = CircleID.make("as_")
    let leaves = [leaf("changes", "peer.accept", "peer:\(invite.fp)", ["group": .text(invite.group), "fp": .text(invite.fp), "person": .text(person)]),
                  leaf("askers", "asker.peer", asker, ["person": .text(person), "root": .text(invite.fp)])] + nameLeaves
    guard let (_, signer) = await write(op: "peer.accept", leaves: leaves, content: rows, path: "api/v1/peers/accept",
                                        extra: ["code": .text(invite.code)], reason: connectReason)
    else { return nil }
    await load()
    refreshRevocation()
    if !revocationKept { await keepRevocation(signer: signer) }
    return invite.fp
  }

  /// The inviting side's answer to a `paired` card: whose Suslik connected (asker.peer, and person.name for a new one).
  public func bind(_ fp: String, whose: Whose) async {
    let (person, nameLeaves, rows) = personLeaves(whose)
    let leaves = [leaf("askers", "asker.peer", CircleID.make("as_"), ["person": .text(person), "root": .text(fp)])] + nameLeaves
    guard await write(op: "asker.peer", leaves: leaves, content: rows, path: "api/v1/peers/\(fp)/bind", reason: String(localized: "Save")) != nil
    else { return }
    await load()
  }

  /// "Matches": the owners compared the safety numbers (read aloud, or one scanned the other's QR). Signs peer.verify
  /// with both fingerprints, only for a number worked out here.
  public func verify(_ fp: String) async {
    guard case .ready(_, _, let own)? = safety[fp] else { return }
    let body: Value = ["peer": .text(fp), "fp_self": .text(own), "fp_peer": .text(fp), "version": .int(Int64(Safety.version))]
    guard await write(op: "peer.verify", leaves: [leaf("changes", "peer.verify", "verify:\(fp)", body)], path: "api/v1/peers/\(fp)/verify",
                      reason: String(localized: "Mark as verified: the safety numbers match")) != nil
    else { return }
    await load()
  }

  /// A scanned safety QR: true (and nothing signed yet) when it is this pair's.
  public func scannedMatches(_ text: String, peer fp: String) -> Bool {
    guard case .ready(_, _, let own)? = safety[fp] else { return false }
    return Safety.matches(scanned: text, own: own, peer: fp)
  }

  /// Remove a Suslik, and optionally block it: peer.remove {peer, block} and, when it is bound, asker.revoke {asker}.
  public func remove(_ fp: String, block: Bool) async -> Bool {
    var leaves = [leaf("changes", "peer.remove", "peer:\(fp)", ["peer": .text(fp), "block": .bool(block)])]
    if let asker = peer(fp)?.asker { leaves.append(leaf("askers", "asker.revoke", asker, ["asker": .text(asker)])) }
    guard let (v, _) = await write(op: "peer.remove", leaves: leaves, method: "DELETE", path: "api/v1/peers/\(fp)",
                                   reason: String(localized: "Remove"))
    else { return false }
    if v["federation"] != nil {
      notice = Notice(text: String(localized: "Removed. Their Suslik will be told when the link to other Susliks is back."), bad: false)
    }
    await load()
    return true
  }

  /// "Ask their Suslik": the exact body {text, owner_only, lang?} is bound by its hash in peer.ask (an approval
  /// only, never appended). It leaves at the next delivery slot.
  public func ask(_ fp: String, text: String, ownerOnly: Bool, lang: String? = Locale.current.language.languageCode?.identifier) async -> Bool {
    let t = text.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, t.unicodeScalars.count <= Self.askMax else { return false }
    let frame = Self.askBody(text: t, ownerOnly: ownerOnly, lang: lang)
    guard let sha = try? Bytes.dhash(frame) else { return false }
    var extra: [String: Value] = ["text": .text(t), "owner_only": .bool(ownerOnly)]
    if let lang, !lang.isEmpty { extra["lang"] = .text(lang) }
    guard await write(op: "peer.ask", leaves: [leaf("changes", "peer.ask", "ask:\(sha)", ["peer": .text(fp), "type": "ask", "body_sha256": .text(sha)])],
                      path: "api/v1/peers/\(fp)/asks", extra: extra, reason: String(localized: "Ask their Suslik")) != nil
    else { return false }
    await loadAsked()
    return true
  }

  /// The longest question, in characters (code points), as desk-core counts them.
  public static let askMax = 1000

  /// What peer.ask's `body_sha256` hashes: exactly {text, owner_only}, plus lang when it is set.
  nonisolated static func askBody(text: String, ownerOnly: Bool, lang: String?) -> Value {
    var b: [String: Value] = ["text": .text(text), "owner_only": .bool(ownerOnly)]
    if let lang, !lang.isEmpty { b["lang"] = .text(lang) }
    return .object(b)
  }

  /// After a restore: rejoin each quarantined group (peer.rejoin {group}), one envelope each under one confirmation.
  public func rejoin(groups: [String]) async {
    var signer: ApproverSigner?
    for g in groups {
      guard let (_, s) = await write(op: "peer.rejoin", leaves: [leaf("changes", "peer.rejoin", "rejoin:\(g)", ["group": .text(g)])],
                                     path: "api/v1/peers/rejoin", reason: String(localized: "Rejoin"), signer: signer)
      else { break }
      signer = s
    }
    await load()
  }

  /// The groups a `restored` or `quarantined` card asks to rejoin.
  public func groupsToRejoin(_ card: Card) -> [String] {
    if let g = card.group { return [g] }
    return peers.filter(\.quarantined).compactMap(\.group)
  }

  /// On the hub's side: a restored Suslik asks to rejoin; accepted (peer.add {group, peer}) after he checked with its
  /// owner.
  public func acceptRejoin(_ card: Card) async {
    guard let g = card.group, let p = card.peer else { return }
    guard await write(op: "peer.add", leaves: [leaf("changes", "peer.add", "add:\(g):\(p)", ["group": .text(g), "peer": .text(p)])],
                      path: "api/v1/peers/rejoin/accept", reason: String(localized: "Accept")) != nil
    else { return }
    await load()
  }

  /// A card read and put away (unsigned).
  public func dismiss(_ card: Card) async {
    do {
      _ = try await backend.sectionsData("POST", "api/v1/peers/cards/\(card.id)/dismiss", query: [], body: Data("{}".utf8))
      cards.removeAll { $0.id == card.id }
    } catch {
      notice = Notice(text: (error as? GatewayError)?.isNetwork == true ? needsServer : PlainReason.of(error), bad: true)
    }
  }

  // MARK: the pre-signed revocation (spec §10.7)

  /// Whether this device keeps the pre-signed revocation (and can send it without the server).
  public private(set) var revocationKept = false
  /// The last time it was sent: how many connected Susliks took it, of how many.
  public private(set) var revocationSent: (told: Int, of: Int)?
  /// Posts a notice to a peer's `<endpoint>/notice`, directly and never through the gateway: → the HTTP status, nil
  /// when it was not reached. The demo's answers 202.
  @ObservationIgnored public var notify: @Sendable (URL, Data) async -> Int? = PeerNotice.post

  /// Reads whether this device keeps a revocation.
  public func refreshRevocation() { revocationKept = circles.device.revocationNotice() != nil }

  /// Asks the server for the pre-signed revocation, sealed to this device's key-agreement key (peer.revocation
  /// {agree_pub}, an approval only), and keeps it with the connected Susliks' endpoints. With [signer] (right after
  /// another change he confirmed) it asks no new confirmation and says nothing when it fails: the explicit button is
  /// still there. → whether it is kept.
  @discardableResult
  public func keepRevocation(signer: ApproverSigner? = nil) async -> Bool {
    let quiet = signer != nil, before = notice
    guard let pub = try? circles.device.revocationAgreePub(), let obj = try? Revocation.obj(agreePub: pub) else { return false }
    let fp = pinnedRoot ?? selfFP
    guard let (v, _) = await write(op: "peer.revocation", leaves: [leaf("changes", "peer.revocation", obj, ["agree_pub": .text(pub)])],
                                   path: "api/v1/peers/revocation", reason: String(localized: "Keep the revocation on this device"), signer: signer)
    else { if quiet { notice = before }; return false }
    guard let wrapped = v["wrapped"]?.string, v["fp"]?.string.map({ $0 == fp }) ?? true,
      (try? circles.device.keepRevocation(wrapped: wrapped, fp: fp)) != nil
    else {
      if !quiet { notice = Notice(text: String(localized: "Your server's revocation doesn't open on this device. Nothing was kept."), bad: true) }
      return false
    }
    keepEndpoints()
    refreshRevocation()
    return true
  }

  /// The endpoints the revocation goes to: every Suslik this device has seen connected, kept beside it so that a
  /// server that hides a peer later can't keep it from being told.
  func keepEndpoints() {
    let kept = circles.device.revocationEndpoints
    let all = kept + peers.map(\.endpoint).filter { Revocation.noticeURL(endpoint: $0) != nil && !kept.contains($0) }
    if all != kept { circles.device.revocationEndpoints = Array(all.suffix(500)) }
  }

  /// "My server was taken over: revoke my Suslik": posts the kept notice, unchanged, to each connected Suslik's
  /// `<endpoint>/notice`, directly. Needs no server, only the network. → how many took it (202).
  @discardableResult
  public func revokeMySuslik() async -> (told: Int, of: Int)? {
    guard let body = circles.device.revocationNotice() else {
      notice = Notice(text: String(localized: "This device doesn't keep a revocation."), bad: true)
      return nil
    }
    let urls = Array(Set(circles.device.revocationEndpoints.compactMap(Revocation.noticeURL)))
    working = true
    defer { working = false }
    let post = notify
    let told = await withTaskGroup(of: Bool.self) { g in
      for u in urls { g.addTask { (await post(u, body)).map { (200..<300).contains($0) } ?? false } }
      var n = 0
      for await ok in g where ok { n += 1 }
      return n
    }
    revocationSent = (told, urls.count)
    notice = Notice(text: String(localized: "Your revocation reached \(told) of \(urls.count) connected Susliks."), bad: told < urls.count)
    return (told, urls.count)
  }
}

/// The revocation notice's direct post to a peer (spec §14.1: not through the gateway).
public enum PeerNotice {
  @Sendable public static func post(_ url: URL, _ body: Data) async -> Int? {
    var r = URLRequest(url: url, timeoutInterval: 20)
    r.httpMethod = "POST"
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.httpBody = body
    guard let (_, res) = try? await URLSession.shared.data(for: r) else { return nil }
    return (res as? HTTPURLResponse)?.statusCode
  }
}
