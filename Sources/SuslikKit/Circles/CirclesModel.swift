import CirclesCore
import Foundation
import Observation
import os

/// Circles for one account (Mac and iPhone alike): Asks with its digest and verified cards, the trust circles and
/// their policies, the people who can ask, Settings ▸ Circles, the approving devices and the recovery code
/// (docs/API.md "Circles: asks, approval, circles, askers"). Reads come from what this device kept first, then the
/// server; every signed change is signed here, at his tap, from what this device verified and showed, and queued with
/// its Idempotency-Key when the server is away. Names and policies on screen come from the chains this device replayed
/// (CirclesLedger), never from an answer.
@MainActor @Observable
public final class CirclesModel {
  public struct Notice: Equatable, Sendable {
    public var text: String
    public var bad: Bool
    public var id = UUID()
    public init(text: String, bad: Bool) { self.text = text; self.bad = bad }
  }

  @ObservationIgnored public let backend: SectionsBackend
  @ObservationIgnored public let device: ApproverDevice
  public let local: LocalWords
  public let queue: SignedQueue
  @ObservationIgnored let files: URL?
  /// Whether the server has circles: nil until it answers, false on 404 / 403 / 501 (no Asks section, no settings).
  public private(set) var available: Bool?
  public internal(set) var state: Value?
  public internal(set) var ledger = CirclesLedger()
  public private(set) var cards: [AskCard] = []
  public private(set) var asksAnswer: Value?
  public private(set) var digest: Value?
  public private(set) var circlesAnswer: Value?
  public private(set) var askersAnswer: Value?
  public private(set) var settingsAnswer: Value?
  public private(set) var approversAnswer: Value?
  public internal(set) var notice: Notice?
  /// Every answer's words, the newest over older ones (so `needsServer` is known offline).
  public private(set) var words: [String: String] = [:]
  /// Asks this device decided whose decision has not reached the server yet ("Will send when you are online").
  public private(set) var decidedHere: Set<String> = []
  /// Readers whose signed mark stays behind the heads of his last change: "your change has not reached {component}".
  public private(set) var notReached: [String] = []
  /// Invite links made on this device, by asker id: "Send again" shows the same link while the invite is unused (the
  /// token is never sent anywhere, so only this device can show it again).
  public internal(set) var invites: [String: URL] = [:]
  /// The newest digest-question sequence taken from each signer: an older one is refused (a replayed question).
  @ObservationIgnored var digestSeqs: [String: Int64] = [:]
  /// The one-time secret of "Approve on this device" while it waits for the enrolled device.
  @ObservationIgnored var pendingSecret: Data?
  public let asksFresh = Freshness()
  public let circlesFresh = Freshness()
  public let askersFresh = Freshness()
  public let settingsFresh = Freshness()
  /// The device's day (YYYY-MM-DD) for "about today": injectable for tests and pictures.
  @ObservationIgnored public var today: () -> String = { When.ymd(Date()) }
  @ObservationIgnored public var now: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  /// Narrowings posted straight to desk-gate (`https://<asker host>/v1/narrow`), around the gateway and desk-core.
  @ObservationIgnored public var direct: (@Sendable (String, Data) async -> Void)?

  public init(backend: SectionsBackend, device: ApproverDevice, files: URL? = nil, local: LocalWords = LocalWords()) {
    self.backend = backend
    self.device = device
    self.files = files
    self.local = local
    queue = SignedQueue(url: files?.appendingPathComponent("circles-queue.json"))
    for f in [asksFresh, circlesFresh, askersFresh, settingsFresh] { f.keeps = backend.keepsAnswers }
    if let files { ledger = CirclesLedger.load(from: files.appendingPathComponent("circles-ledger.json"), pinned: device.pinnedFingerprint) }
    decidedHere = Set(queue.pending.filter { $0.kind == .decide }.map(\.target))
    if !queue.droppedApprover.isEmpty {
      Self.log.notice("dropped \(self.queue.droppedApprover.count) approver change(s) left signed in the outbox: never sent")
      tellDroppedApprover = true
    }
    queue.onOutcome = { [weak self] w, o in self?.took(w, o) }
  }

  public func word(_ k: String) -> String { words[k] ?? Self.pendingWords[k].flatMap { $0[words["lang"] ?? "en"] ?? $0["en"] } ?? "" }
  /// desk-core words a screen is built against before fd-core sends them, each with a placeholder by language:
  /// word(_:) reads desk-core's own the moment an answer carries it. CirclesWordsGuardTests fails once the vendored
  /// core_words.json has one, so the placeholder is deleted then. None now.
  nonisolated public static let pendingWords: [String: [String: String]] = [:]
  /// A word with a count ({n}): its plural form for [n] in the words' own language, through the one reader
  /// (Plural.word). Words naming no language this app knows read their #other form, said once in the log.
  public func word(_ k: String, n: Int) -> String {
    if !Plural.knows(words["lang"]), !words.isEmpty, !saidUnknownLanguage {
      saidUnknownLanguage = true
      Self.log.error("circles words name no language this app knows (\(self.words["lang"] ?? "none", privacy: .public)): counted words read #other")
    }
    return Plural.word(words, k, n: n)
  }
  @ObservationIgnored private(set) var saidUnknownLanguage = false
  private static let log = Logger(subsystem: "me.jagajaga.suslik.mac", category: "circles")
  /// Memory ▸ Contours, for the owner's own names of the contours a verdict or a circle names (the Store sets it).
  @ObservationIgnored public weak var contours: ContoursModel?
  public func contourName(_ id: String) -> String? { contours?.shown?[id: id]?.name }
  public func has(_ k: String) -> Bool { words[k] != nil }
  public var needsServer: String { word("needsServer") }
  /// The locale a date inside desk-core's words is written in: the words' language (owner_lang), so "до {date}" reads
  /// "до 17 дек." for a Russian owner whatever the app's own language; the device's own locale when they agree.
  public var wordsLocale: Locale { Self.deskCoreLocale(words["lang"] ?? local.lang) }

  /// The locale desk-core writes its own dates in, for its words' language: English as en_GB writes it ("Thu 14 Jan",
  /// "10:00"), any other language as itself ("чт, 14 янв."). A date the app sets into those words takes the same, so a
  /// card never says "Thu, Jan 14" beside desk-core's "Thu 14 Jan", whatever the device's region.
  public nonisolated static func deskCoreLocale(_ lang: String) -> Locale { Locale(identifier: lang == "en" ? "en_GB" : lang) }

  /// The Asks place's and Circles' own names, in the owner's language (desk-core's title.asks and title.circles, or its
  /// page's own title): wherever the app names them, the sidebar, the column, the phone's menu and Settings. nil before
  /// any words came, when the app's own English name stands in.
  public var asksTitle: String? { Self.title(asksAnswer?["title"]?.string, words["title.asks"]) }
  public var circlesTitle: String? { Self.title(circlesAnswer?["title"]?.string, words["title.circles"]) }
  static func title(_ page: String?, _ word: String?) -> String? { [page, word].compactMap { $0 }.first { !$0.isEmpty } }
  public func dismissNotice() { notice = nil }

  func learn(_ v: Value?) {
    for (k, x) in v?["words"]?.object ?? [:] { if let s = x.string { words[k] = s } }
    // an approver change dropped from the outbox: said in desk-core's words once they are here
    if tellDroppedApprover, !needsServer.isEmpty { notice = Notice(text: needsServer, bad: true); tellDroppedApprover = false }
  }
  @ObservationIgnored var tellDroppedApprover = false

  // MARK: the approver state (app-local banner)

  /// The banner key of this device's approver state, worked out from the verified chains (the server's `approver` is a
  /// hint only): nil when it approves normally.
  public var banner: String? {
    guard state?["genesis"]?.string == "done" else { return state == nil ? nil : "banner.no_genesis" }
    guard let st = ledger.state else { return nil }
    if st.rotations.contains(where: { !$0.cancelled && !$0.settled && $0.effectiveMs > now() }) { return "banner.rotation_pending" }
    guard let key = device.keyID, let a = st.approvers[key] else { return "banner.not_approver" }
    if a.revokedAt != nil { return "banner.revoked" }
    if suspended { return "banner.suspended" }
    let mine = approverStanding(key)?.state ?? state?["approver"]?.string
    return mine == "provisional" ? "banner.provisional" : nil
  }

  /// Whether this device may approve answers and changes: an approver key the chains hold and have not revoked, and
  /// not suspended (a suspended one keeps only what canSign(_:) names).
  public var canApprove: Bool { keyValid && !suspended }

  /// Whether this device may sign [op]: a suspended one only stops everything, revokes an asker or suspends one.
  public func canSign(_ op: String) -> Bool { keyValid && (!suspended || Self.suspendedOps.contains(op)) }
  nonisolated public static let suspendedOps: Set<String> = ["stop.all", "asker.revoke", "asker.suspend"]

  private var keyValid: Bool {
    guard let key = device.keyID, let st = ledger.state else { return false }
    return st.keyValid(key)
  }

  /// This device is suspended: a recovery revocation waits on it (GET /v1/approvers; the state's `approver` hint
  /// before that answer came).
  public var suspended: Bool {
    guard let key = device.keyID else { return false }
    return (approverStanding(key)?.state ?? state?["approver"]?.string) == "suspended"
  }

  /// An approving device's state (GET /v1/approvers: active, provisional, suspended or revoked) and until when: a
  /// device added with the recovery code is provisional until provisional_until (72 hours); one a waiting recovery
  /// revocation names is suspended until that revocation's effective_at.
  public struct ApproverStanding: Equatable, Sendable {
    public var state: String
    public var until: Int64?
  }

  public func approverStanding(_ key: String) -> ApproverStanding? {
    guard let a = (approversAnswer?["approvers"]?.array ?? []).first(where: { $0["key"]?.string == key }), let s = a["state"]?.string else { return nil }
    switch s {
    case "provisional": return ApproverStanding(state: s, until: a["provisional_until"]?.int)
    case "suspended":
      let at = (approversAnswer?["revocations"]?.array ?? []).filter { $0["key"]?.string == key }.compactMap { $0["effective_at"]?.int }.min()
      return ApproverStanding(state: s, until: at)
    default: return ApproverStanding(state: s, until: nil)
    }
  }

  /// The approving devices' rows in a fixed order: this device first, the other devices by when they were added
  /// (then by key, as the genesis adds several at once), the recovery code last.
  public var approverKeys: [String] {
    guard let st = ledger.state else { return [] }
    return Self.approverOrder(st.approvers.values.filter { st.keyValid($0.key) }.map { ($0.key, $0.kind, $0.added) }, mine: device.keyID)
  }

  nonisolated static func approverOrder(_ approvers: [(key: String, kind: String, added: Int)], mine: String?) -> [String] {
    func rank(_ a: (key: String, kind: String, added: Int)) -> Int { a.kind == "recovery" ? 2 : a.key == mine ? 0 : 1 }
    return approvers.sorted { a, b in (rank(a), a.added, a.key) < (rank(b), b.added, b.key) }.map(\.key)
  }

  /// How an approving device's row is marked, as Android marks it: "suspended" (red) while a recovery removes it,
  /// "provisional" (amber) until its provisional_until, nil when it approves normally.
  public func approverMark(_ key: String) -> String? {
    guard let s = approverStanding(key) else { return nil }
    switch s.state {
    case "suspended": return s.state
    case "provisional": return (s.until ?? .max) > now() ? s.state : nil
    default: return nil
    }
  }

  /// The approving-devices row's second line for a provisional or suspended device, with until when; nil otherwise.
  public func approverLine(_ key: String) -> String? {
    guard let s = approverStanding(key), ["provisional", "suspended"].contains(s.state), let until = s.until else { return nil }
    // a day and a time in the words' own language (never the app's "Today"), as the sentence around it is
    let d = Date(timeIntervalSince1970: Double(until) / 1000)
    let at = "\(When.monthDay(d, now: Date(timeIntervalSince1970: Double(now()) / 1000), locale: wordsLocale)), \(When.time(d, locale: wordsLocale))"
    return word("line.approver.\(s.state)").replacingOccurrences(of: "{date}", with: at)
  }

  public var headsBehind: Bool { ledger.alarm != .ok }

  // MARK: reading

  /// Whether the server has circles, and where the genesis stands.
  public func loadState() async {
    do {
      let v = try await get("api/v1/circles/state")
      state = v
      available = true
      learn(v)
    } catch let g as GatewayError where [403, 404, 501].contains(g.status) {
      available = false
    } catch {}
  }

  /// The chains, from what this device holds on: replayed, checked against what it saw, kept.
  public func loadLogs() async {
    guard let v = try? await get("api/v1/logs", ["since": ledger.since]) else { return }
    ledger.take(v, pinned: device.pinnedFingerprint, now: now())
    if let files { ledger.save(to: files.appendingPathComponent("circles-ledger.json")) }
    learn(v)
    marks(v["marks"])
  }

  /// The Asks place: the cards and, beside them, the state its banners read. Neither waits for the other, so a server
  /// that does not answer leaves what this device kept on screen ("Updating…"), not a spinner.
  public func loadAsksPlace() async {
    await withDiscardingTaskGroup { g in
      if state == nil { g.addTask { await self.loadState() } }
      // the contours' own names, for a held answer's "Touches: …"
      if let c = contours { g.addTask { await c.loadIfNeeded() } }
      g.addTask { await self.loadAsks() }
    }
  }

  /// Asks: the digest and the cards, each card checked here. The cards are asked for at once, checked against the chains
  /// this device kept, and checked again when the newest chains come.
  public func loadAsks() async {
    await withDiscardingTaskGroup { g in
      g.addTask { await self.loadLogs(); await self.recheck() }
      if askersAnswer == nil { g.addTask { await self.loadAskers() } }
      g.addTask { await self.fetchAsks() }
    }
  }

  private func fetchAsks() async {
    await asksFresh.load({ [backend] in
      let a = try Value.parse(json: try await backend.sectionsData("GET", "api/v1/asks", query: [URLQueryItem(name: "state", value: "open")], body: nil))
      let d = try? Value.parse(json: try await backend.sectionsData("GET", "api/v1/asks/digest", query: [], body: nil))
      return (a, d)
    }) { [weak self] (a: Value, d: Value?) in
      guard let self else { return }
      self.asksAnswer = a
      self.digest = d
      self.learn(a)
      self.learn(d)
      self.recheck()
    }
  }

  /// The cards checked again against the newest chains.
  func recheck() {
    let ctx = AskCard.Context(ledger: ledger, credPubs: credPubs, host: askerHost, today: today(), now: now())
    cards = (asksAnswer?["cards"]?.array ?? []).map { AskCard(item: $0, context: ctx) }
  }

  public var askerHost: String? { state?["asker_host"]?.string ?? askersAnswer?["host"]?.string }

  /// cred_sha256 -> cred_pub from the askers answer, kept only where the hash matches.
  var credPubs: [String: String] {
    var out: [String: String] = [:]
    for p in askersAnswer?["people"]?.array ?? [] {
      for d in p["devices"]?.array ?? [] {
        if let h = d["cred_sha256"]?.string, let pub = d["cred_pub"]?.string, (try? Asker.credentialHash(pub)) == h { out[h] = pub }
      }
    }
    return out
  }

  /// Circles, beside the newest chains (their names), neither waiting for the other.
  public func loadCircles() async {
    await withDiscardingTaskGroup { g in
      g.addTask { await self.loadLogs() }
      g.addTask { await self.fetchCircles() }
    }
  }

  private func fetchCircles() async {
    await circlesFresh.load({ [backend] in try Value.parse(json: try await backend.sectionsData("GET", "api/v1/trust-circles", query: [], body: nil)) }) {
      [weak self] v in
      self?.circlesAnswer = v
      self?.learn(v)
    }
  }

  public func loadAskers() async {
    await askersFresh.load({ [backend] in try Value.parse(json: try await backend.sectionsData("GET", "api/v1/askers", query: [], body: nil)) }) {
      [weak self] v in
      self?.askersAnswer = v
      self?.learn(v)
      self?.recheck()
    }
  }

  public func loadSettings() async {
    await settingsFresh.load({ [backend] in try Value.parse(json: try await backend.sectionsData("GET", "api/v1/circles-settings", query: [], body: nil)) }) {
      [weak self] v in
      self?.settingsAnswer = v
      self?.learn(v)
    }
    if let v = try? await get("api/v1/approvers") {
      approversAnswer = v
      learn(v)
    }
  }

  func get(_ path: String, _ q: [String: String] = [:]) async throws -> Value {
    try Value.parse(json: try await backend.sectionsData("GET", path, query: q.map { URLQueryItem(name: $0.key, value: $0.value) }, body: nil))
  }

  // MARK: names (verified, or "Unverified")

  public func personName(_ id: String) -> String { ledger.personName(id) ?? local("card.unverified_name") }
  /// The line under a waiting card: why it is ready or not, in the app-local words for its ready code (§15.2).
  public func readyLine(_ c: AskCard) -> String { local.ready(c.readyCode, person: personName(c.person)) }
  public func circleName(_ id: String?) -> String? { id.map { ledger.circleName($0) ?? local("card.unverified_name") } }

  // MARK: what the screens draw

  /// What the Asks badge and its row's line count, from one list so they never disagree: every card (any state), and
  /// the ones waiting for him (open, undecided, not queued, whatever their readiness: in v1 every answer is his
  /// decision), with how many of those need his own answer.
  /// The waiting cards by digest group (DigestGroups, the table desk-core's digest counts by).
  public struct AsksTally: Equatable, Sendable {
    public let cards: Int
    public let waiting: Int
    public var ready = 0
    public var needsAnswer = 0
    public var review = 0
    public var held = 0
    public init(cards: Int, waiting: Int, ready: Int = 0, needsAnswer: Int = 0, review: Int = 0, held: Int = 0) {
      self.cards = cards; self.waiting = waiting; self.ready = ready; self.needsAnswer = needsAnswer; self.review = review; self.held = held
    }
  }

  public var asksTally: AsksTally {
    let w = waitingCards
    let n = { (g: String) in w.filter { DigestGroups.group($0.readyCode) == g }.count }
    return AsksTally(cards: cards.count, waiting: w.count, ready: n("ready"), needsAnswer: n("needs_answer"), review: n("review"), held: n("held"))
  }

  /// The badge on Asks (the sidebar, the list's row, the phone's menu).
  public var asksBadge: Int { asksTally.waiting }

  /// The Asks row's line, in desk-core's words: "6 waiting for you", the same n as the badge, then what of them by
  /// digest group, as the digest's lines count them ("· 2 need your own answer · 1 to review · 1 is held"); "No
  /// questions yet" with no cards, "All answered" once none waits. Not the page's intro, which a sidebar row cuts.
  public var asksRowLine: String {
    asksAnswer == nil ? "" : Self.asksLine(asksTally, word: { self.word($0) }, count: { self.word($0, n: $1) })
  }

  /// An invite's row: inviteLink ("Invite link: {link}") around desk-core's state line, whose {date} is the reader's
  /// day of opened_at (the first device's registration); a line without one stays as it came.
  public static func inviteLine(_ inv: Value, word: (String) -> String, now: Date = Date(), locale: Locale = .autoupdatingCurrent) -> String {
    var line = inv["line"]?.string ?? ""
    if let ms = inv["opened_at"]?.int {
      line = line.replacingOccurrences(of: "{date}", with: When.monthDay(Date(timeIntervalSince1970: Double(ms) / 1000), now: now, locale: locale))
    }
    return word("inviteLink").replacingOccurrences(of: "{link}", with: line)
  }

  /// A device's title, the one place it is made (a kind from desk-core slots in here): device.passkey, "Passkey ·
  /// added 11 Dec", its {date} the reader's day of registered_at (the year only when it is another one).
  public static func deviceTitle(_ d: Value, word: (String) -> String, now: Date = Date(), locale: Locale = .autoupdatingCurrent) -> String {
    let at = d["registered_at"]?.int.map { When.monthDay(Date(timeIntervalSince1970: Double($0) / 1000), now: now, locale: locale) } ?? ""
    return word("device.passkey").replacingOccurrences(of: "{date}", with: at)
  }

  /// A device's second line: desk-core's state, then its key's fingerprint ("Confirmed · 4F2A 91C0", the first 8 hex
  /// digits of cred_sha256), which tells two passkeys added the same day apart.
  /// A device desk-gate refused a sign-in from because its passkey may have been copied (GET /askers' `copied_at`,
  /// its line desk-core's line.device.copied): its row says so, with Revoke and a new invite beside it.
  public static func deviceCopied(_ d: Value) -> Bool { d["copied_at"].map { !$0.isNull } ?? false }

  /// The copied-passkey menu's header: which passkey, then why ("Passkey · added 11 Dec: Sign-in refused: this
  /// passkey may have been copied"), both desk-core's words.
  public static func copiedHeader(_ d: Value, word: (String) -> String, now: Date = Date(), locale: Locale = .autoupdatingCurrent) -> String {
    "\(deviceTitle(d, word: word, now: now, locale: locale)): \(word("line.device.copied"))"
  }

  public static func deviceLine(_ d: Value, credSHA256: String) -> String {
    let h = credSHA256.prefix(8).uppercased()
    let print = h.count == 8 ? "\(h.prefix(4)) \(h.suffix(4))" : String(h)
    return [d["line"]?.string ?? "", print].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  static func asksLine(_ t: AsksTally, word: (String) -> String, count: (String, Int) -> String) -> String {
    if t.cards == 0 { return word("line.asks.none") }
    if t.waiting == 0 { return word("line.asks.allClear") }
    var parts = [count("line.asks", t.waiting)]
    // what of them, in the digest's order and words
    for (k, n) in [("lines.no_draft", t.needsAnswer), ("lines.review", t.review), ("lines.held", t.held)] where n > 0 { parts.append(count(k, n)) }
    return parts.joined(separator: " · ")
  }

  /// Cards still open, with the ones decided here (and not yet acknowledged) taken out of the list.
  public var openCards: [AskCard] { cards.filter { $0.state == "open" || $0.state == "changed" } }
  public var readyCards: [AskCard] { openCards.filter { $0.ready && !decidedHere.contains($0.ask) && $0.decided == nil } }
  /// The cards still waiting for him, ready or not: the Asks badge everywhere (the list shows one card each).
  public var waitingCards: [AskCard] { openCards.filter { !decidedHere.contains($0.ask) && $0.decided == nil } }

  /// The person's cards, grouped in the order they first asked.
  public var batches: [(person: String, cards: [AskCard])] {
    var order: [String] = []
    var by: [String: [AskCard]] = [:]
    for c in openCards {
      if by[c.person] == nil { order.append(c.person) }
      by[c.person, default: []].append(c)
    }
    return order.map { ($0, by[$0]!) }
  }

  // MARK: signing

  /// The counter floor the chains hold for this key.
  var counterFloor: Int64 {
    max(approversAnswer?["counters"]?[device.keyID ?? ""]?.int ?? 0, ledger.state?.lastCounter(key: device.keyID ?? "") ?? 0)
  }

  /// One envelope over [leaves], signed with one confirmation, at this device's time moved by [clockOffset] (ms: the
  /// server's time less this device's, after a `clock` refusal).
  func sign(op: String, leaves: [Value], reason: String, signer: ApproverSigner? = nil, clockOffset: Int64 = 0) async throws -> (Envelope.Signed, ApproverSigner) {
    let s = try signer ?? device.signer(reason: reason)
    let env = Envelope.make(op: op, key: s.keyID, ctr: device.nextCounter(floor: counterFloor), heads: ledger.heads, ts: now() + clockOffset)
    return (try await Envelope.sign(env: env, leaves: leaves, signer: s), s)
  }

  /// Signs [leaves] under [op], sends them to [path] (queued when the server is away), then, online, posts
  /// `heads.min` on the direct path under the same confirmation. → the server's answer, nil when it waits or was refused
  /// (the notice says which).
  @discardableResult
  func signedWrite(op: String, leaves: [Value], method: String = "POST", path: String, extra: [String: Value] = [:], kind: SignedWrite.Kind = .change,
                   target: String, reason: String, queueOffline: Bool = true, narrowing: Bool = false) async -> Value? {
    guard canSign(op) else { notice = Notice(text: local(suspended ? "banner.suspended" : "banner.not_approver"), bad: true); return nil }
    // an approver change is signed as it is sent, never kept signed in the outbox: offline it is refused here
    let queueOffline = queueOffline && !Self.sentAtOnce(op: op, leaves: leaves)
    let signed: Envelope.Signed, signer: ApproverSigner
    do { (signed, signer) = try await sign(op: op, leaves: leaves, reason: reason) }
    catch ApproverDevice.Failure.cancelled { return nil }
    catch { notice = Notice(text: PlainReason.of(error), bad: true); return nil }
    var body = signed.wire.object ?? [:]
    for (k, v) in extra { body[k] = v }
    if narrowing, let direct, let host = askerHost { await direct(host, signed.wire.jsonData) }
    let w = SignedWrite(kind: kind, method: method, path: path, body: .object(body), target: target)
    if kind == .decide { decidedHere.insert(target) }
    if queueOffline {
      queue.add(w)
      await queue.flush(backend)
      if queue.pending.contains(where: { $0.id == w.id }) {
        notice = Notice(text: word("willSendOnline").isEmpty ? needsServer : word("willSendOnline"), bad: false)
        return nil
      }
      guard let done = lastDone[w.id] else { return nil }
      lastDone[w.id] = nil
      await afterChange(done, signer: signer)
      return done
    }
    // sent at once: a `clock` or `heads` refusal is signed again once, from the server's time or at the chains'
    // verified heads, and sent again; a second refusal shows the server's words (suslik #140, client rules)
    var o = await SignedQueue.send(w, backend)
    if let again = await signedAgain(o, op: op, leaves: leaves, signer: signer, body: body) {
      o = await SignedQueue.send(SignedWrite(kind: kind, method: method, path: path, body: again, target: target), backend)
    }
    switch o {
    case .done(let d):
      let v = (try? Value.parse(json: d)) ?? .null
      learn(v)
      await afterChange(v, signer: signer)
      return v
    case .later:
      notice = Notice(text: needsServer, bad: true)
    case .again(let t, _), .refused(let t, _), .clock(let t, _), .heads(let t, _):
      notice = Notice(text: t, bad: true)
    }
    if kind == .decide { decidedHere.remove(target) }
    return nil
  }

  /// The body to send once more after [o], signed again under [signer]: from the server's time after `clock`, at the
  /// chains' heads read again after `heads` (only when they are the heads the server named). nil: nothing to retry.
  func signedAgain(_ o: SignedOutcome, op: String, leaves: [Value], signer: ApproverSigner, body old: [String: Value]) async -> Value? {
    let offset: Int64
    switch o {
    case .clock(_, let serverTime): offset = serverTime - now()
    case .heads(_, let heads):
      await loadLogs()
      guard heads.isEmpty || heads == ledger.heads else { return nil }
      offset = 0
    default: return nil
    }
    guard let (signed, _) = try? await sign(op: op, leaves: leaves, reason: "", signer: signer, clockOffset: offset) else { return nil }
    var body = signed.wire.object ?? [:]
    for (k, v) in old where body[k] == nil { body[k] = v }
    return .object(body)
  }

  /// Approver changes (approver.*, recovery.*, component.*, or any leaf on the approvers chain) go out at once or
  /// not at all: desk-core takes one only signed close to its own time and after the chain's newest, so a record
  /// signed offline and sent later would be refused, or worse, land out of order.
  nonisolated static func sentAtOnce(op: String, leaves: [Value]) -> Bool {
    ["approver.", "recovery.", "component."].contains { op.hasPrefix($0) } || op == "heads.accept"
      || leaves.contains { $0["chain"]?.string == "approvers" || $0["op"]?.string == "heads.accept" }
  }

  @ObservationIgnored private var lastDone: [String: Value] = [:]

  func took(_ w: SignedWrite, _ o: SignedOutcome) {
    switch o {
    case .done(let d):
      let v = (try? Value.parse(json: d)) ?? .null
      learn(v)
      lastDone[w.id] = v
      if w.kind == .decide { decidedHere.remove(w.target) }
      for r in v["results"]?.array ?? [] where r["state"]?.string != "queued" {
        if let line = r["line"]?.string { notice = Notice(text: line, bad: r["state"]?.string == "refused") }
      }
    case .later: break
    // from the outbox, signed when it was made: at heads a restore has moved past, it is signed again at the chains'
    // heads and sent once (a decision queued before a restore); never again from the server's time (`clock`)
    case .heads(let t, _):
      Task { await resend(w, o, words: t) }
    case .again(let t, _), .refused(let t, _), .clock(let t, _):
      if w.kind == .decide { decidedHere.remove(w.target) }
      notice = Notice(text: t, bad: true)
    }
  }

  /// [w] from the outbox, refused with `heads`: signed again under a new confirmation and sent once; refused again,
  /// the server's words show.
  func resend(_ w: SignedWrite, _ o: SignedOutcome, words: String) async {
    let v = (try? Value.parse(json: w.body)) ?? .null
    let op = v["env"]?["op"]?.string ?? "", leaves = (v["leaves"]?.array ?? []).compactMap { $0["leaf"] }
    var outcome = o
    if let signer = try? device.signer(reason: word("save")),
       let body = await signedAgain(o, op: op, leaves: leaves, signer: signer, body: v.object ?? [:]) {
      outcome = await SignedQueue.send(SignedWrite(kind: w.kind, method: w.method, path: w.path, body: body, target: w.target), backend)
    }
    switch outcome {
    case .done: took(w, outcome)
    case .heads(let t, _): took(w, .refused(t, code: "heads"))
    default: took(w, outcome)
    }
  }

  /// After a change the server took: the logs read again, the readers' marks compared, and `heads.min` posted on the
  /// direct path, signed under the same confirmation.
  func afterChange(_ v: Value, signer: ApproverSigner) async {
    await loadLogs()
    marks(v["applied"]?["marks"])
    if let direct, let host = askerHost, ledger.state != nil {
      let body: Value = ["heads": .object(ledger.heads.mapValues { .text($0) }),
                         "seqs": .object(Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, Value.int(Int64(ledger.state!.seq($0)))) }))]
      let leaf = Envelope.changeLeaf(chain: "release", op: "heads.min", obj: "heads.min", baseVersion: ledger.version("release", "heads.min"), body: body)
      if let (s, _) = try? await sign(op: "heads.min", leaves: [leaf], reason: "", signer: signer) { await direct(host, s.wire.jsonData) }
    }
  }

  /// Readers whose signed mark is behind the heads this device holds now.
  func marks(_ list: Value?) {
    guard let st = ledger.state, let marks = list?.array else { return }
    var behind: [String] = []
    for m in marks {
      guard let by = m["by"]?.string, let o = ComponentSig.verify(signed: m, kind: "mark", components: ledger.pinnedComponents.filter { $0.key == by })
      else { continue }
      let seqs = o["seqs"]?.object ?? [:]
      if Envelope.chains.contains(where: { Int(seqs[$0]?.int ?? 0) < st.seq($0) }) { behind.append(by) }
    }
    notReached = behind
  }

  // MARK: deciding asks (spec §8.3)

  /// The envelope op for deciding [n] cards (frontdesk/PROTOCOL.md): one card is `asks.decide1`, which may carry its
  /// change leaves (Remember's widening) and an owner-written body; several are `asks.decide`, a batch the servers take
  /// only as template decisions.
  static func decideOp(cards n: Int) -> String { n == 1 ? "asks.decide1" : "asks.decide" }

  /// Whether one card's decision leaves may go in a batch: no change leaf, no owner body.
  static func batchable(_ leaves: [Value]) -> Bool {
    !leaves.contains { l in
      l["t"]?.string == "change" || (l["t"]?.string == "decision.sender" && (l["kind"]?.string == "owner" || l["body"] != nil))
    }
  }

  /// "Send N ready": every ready card in one envelope, one confirmation. Cards with a blocking flag, owner bodies and
  /// change leaves never go in a batch.
  public func sendReady(_ chosen: [AskCard]) async {
    let candidates = chosen.filter { $0.ready && !$0.blocking }
    guard !candidates.isEmpty, let ha = ledger.heads["approvers"] else { return }
    var leaves: [Value] = [], batch: [AskCard] = []
    for c in candidates {
      guard let l = try? c.decisionLeaves(headsApprovers: ha), Self.batchable(l) else { continue }
      leaves += l
      batch.append(c)
    }
    guard !batch.isEmpty else { return }
    await signedWrite(op: Self.decideOp(cards: batch.count), leaves: leaves, path: "api/v1/asks/decisions", kind: .decide,
                      target: batch.map(\.ask).joined(separator: ","),
                      reason: word("sendReady", n: batch.count))
    for c in batch { decidedHere.insert(c.ask) }
    await loadAsks()
  }

  /// Send one card as drafted, with Remember's widening when he tapped it ([remember]); "Send at this detail once"
  /// ([once]) widens for this answer only. The widening signed is the one shown (rememberLine reads the same leaf),
  /// and only when it is about this card's person and this ask (the servers refuse another with wrong_widen, but a
  /// fold would still record it): exactly one policy.widen leaf, or nothing is signed.
  public func send(_ c: AskCard, remember: Bool = false, once: Bool = false, parts: [Value]? = nil, partial: Bool = false) async {
    guard c.verified, let all = decisionLeaves(c, remember: remember, once: once, parts: parts, partial: partial) else { return }
    await signedWrite(op: Self.decideOp(cards: 1), leaves: all, path: "api/v1/asks/decisions", kind: .decide, target: c.ask, reason: word("send"))
    await loadAsks()
  }

  /// One card's leaves as send signs them; nil when they may not be signed: a Remember that is not about this card's
  /// person and ask, or not exactly one policy.widen leaf with Remember (none without). [widen]: the card's own.
  func decisionLeaves(_ c: AskCard, remember: Bool, once: Bool = false, parts: [Value]? = nil, partial: Bool = false,
                      widen: Value? = nil) -> [Value]? {
    guard let ha = ledger.heads["approvers"] else { return nil }
    var leaves: [Value] = []
    var widenHash: String?
    if remember {
      guard let leaf = rememberLeaf(c, once: once, widen: widen), Self.widenFits(leaf, c) else { return nil }
      widenHash = try? Bytes.hex(Envelope.leafHash(leaf))
      leaves.append(leaf)
    }
    guard let d = try? c.decisionLeaves(parts: parts, partial: partial, widen: widenHash, headsApprovers: ha) else { return nil }
    let all = d + leaves
    return Self.widenLeaves(all).count == (remember ? 1 : 0) ? all : nil
  }

  /// The policy.widen leaf Remember signs for [c]: the card's suggested widening as it came (its person, intent or
  /// contour, precision), from this ask.
  public func rememberLeaf(_ c: AskCard, once: Bool = false, widen: Value? = nil) -> Value? {
    guard let w = widen ?? c.widen else { return nil }
    return widenLeaf(person: w["person"]?.string ?? c.person, widen: w, fromAsk: w["from_ask"]?.string ?? c.ask, once: once)
  }

  /// What Remember will sign, in the app's words, read from the leaf itself (never from the card): "Dana: their
  /// plans, by the hour (was: none)"; nil when that leaf is not one this card may sign.
  public func rememberLine(_ c: AskCard, once: Bool = false, widen: Value? = nil) -> String? {
    guard let leaf = rememberLeaf(c, once: once, widen: widen), Self.widenFits(leaf, c), let b = leaf["body"] else { return nil }
    let name = personName(b["person"]?.string ?? "")
    if let contour = b["contour"]?.string {
      return local("widen.contour", ["person": name, "contour": contourName(contour) ?? local("card.unverified_name")])
    }
    let intent = local.intent(b["intent"]?.string ?? "other"), precision = local.precision(b["precision"]?.string ?? "none")
    if once { return local("widen.once", ["intent": intent, "precision": precision]) }
    return local("widen.intent", ["person": name, "intent": intent, "precision": precision,
                                  "was": local.precision((widen ?? c.widen)?["was"]?.string ?? "none")])
  }

  /// A Remember leaf this card may sign: a policy.widen about the card's own person, from the card's own ask.
  static func widenFits(_ leaf: Value, _ c: AskCard) -> Bool {
    leaf["op"]?.string == "policy.widen" && leaf["body"]?["person"]?.string == c.person && leaf["body"]?["from_ask"]?.string == c.ask
  }

  static func widenLeaves(_ leaves: [Value]) -> [Value] { leaves.filter { $0["op"]?.string == "policy.widen" } }

  func widenLeaf(person: String, widen w: Value, fromAsk: String, once: Bool) -> Value {
    let intent = w["intent"]?.string, contour = w["contour"]?.string
    let obj = contour.map { "widen:\(person):\($0)" } ?? "widen:\(person):\(intent ?? "")"
    let body: Value = ["person": .text(person), "intent": intent.map(Value.text) ?? .null, "contour": contour.map(Value.text) ?? .null,
                       "precision": w["precision"]?.string.map(Value.text) ?? .null, "from_ask": .text(fromAsk), "once": .bool(once), "void": false]
    return Envelope.changeLeaf(chain: "release", op: "policy.widen", obj: obj, baseVersion: ledger.version("release", obj), body: body)
  }

  /// Deny: unsigned, sends nothing; the ask closes at `ask_ttl`.
  public func deny(_ asks: [String]) async {
    let body: Value = ["asks": .array(asks.map { .text($0) })]
    _ = try? await backend.sectionsData("POST", "api/v1/asks/dismiss", query: [], body: body.jsonData)
    await loadAsks()
  }

  /// Undo until the delivery slot: signed `asks.undo`, posted here and on the direct path.
  public func undo(_ c: AskCard) async {
    let obj = "undo:\(c.ask)"
    let leaf = Envelope.changeLeaf(chain: "release", op: "asks.undo", obj: obj, baseVersion: ledger.version("release", obj), body: ["ask": .text(c.ask)])
    await signedWrite(op: "asks.undo", leaves: [leaf], path: "api/v1/asks/\(c.ask)/undo", target: c.ask, reason: word("undo"), narrowing: true)
    await loadAsks()
  }

  /// "Send a polite no": the pack's refusal (no data in it), signed alone; the asker will see it.
  public func politeNo(_ c: AskCard) async {
    guard c.verified, let ha = ledger.heads["approvers"], let leaves = try? c.decisionLeaves(kind: .refusal, headsApprovers: ha) else { return }
    await signedWrite(op: Self.decideOp(cards: 1), leaves: leaves, path: "api/v1/asks/decisions", kind: .decide, target: c.ask, reason: word("politeNo"))
    await loadAsks()
  }

  /// Lifts a probe hold on the ask's person.
  /// "Lift suspension" on a suspended asker's card: `asker.suspend` {asker, on: false} on the askers chain, one change
  /// envelope; the answers desk-core held for it go again.
  public func liftSuspension(_ c: AskCard) async {
    let leaf = Envelope.changeLeaf(chain: "askers", op: "asker.suspend", obj: c.asker, baseVersion: ledger.version("askers", c.asker),
                                   body: ["asker": .text(c.asker), "on": false])
    await signedWrite(op: "asker.suspend", leaves: [leaf], path: "api/v1/circles/changes", target: c.asker, reason: word("liftSuspension"))
    await loadState()
    await loadAsks()
  }

  public func releaseHold(_ c: AskCard) async {
    let obj = "hold:\(c.person)"
    let leaf = Envelope.changeLeaf(chain: "changes", op: "hold.lift", obj: obj, baseVersion: ledger.version("changes", obj), body: ["person": .text(c.person)])
    await signedWrite(op: "hold.lift", leaves: [leaf], path: "api/v1/asks/\(c.ask)/release-hold", target: c.person, reason: word("releaseHold"))
    await loadAsks()
  }

  /// An owner-written body (Edit, "Add a sentence"): the server puts it in canonical form, the app re-hashes and
  /// shows exactly that, signs a text leaf over it for draft-check, and waits for the verdict. → the canonical body,
  /// or nil (refused: the notice names the character).
  public func checkOwnerBody(_ c: AskCard, text: String, lang: String) async -> String? {
    guard canApprove else { return nil }
    let leaf: Value = ["t": "text", "salt": .text(Bytes.salt()), "sha256": .text((try? AskCard.textSHA(text)) ?? "")]
    do {
      let (s, _) = try await sign(op: "draft.check", leaves: [leaf], reason: word("send"))
      var body = s.wire.object ?? [:]
      body["text"] = .text(text)
      body["lang"] = .text(lang)
      let d = try await backend.sectionsData("POST", "api/v1/asks/\(c.ask)/check", query: [], body: Value.object(body).jsonData)
      let v = try Value.parse(json: d)
      learn(v)
      return v["body"]?.string
    } catch ApproverDevice.Failure.cancelled {
      return nil
    } catch {
      notice = Notice(text: PlainReason.of(error), bad: true)
      return nil
    }
  }

  /// draft-check's verdict on an owner body: its class, the hash the decision names, and why it held (its sealed
  /// detail opened with the audit key: the names it found, the contours it touched, how many hidden notes).
  public struct Verdict: Sendable, Equatable {
    public let cls: String
    public let sha: String
    public var names: [String] = []
    public var contours: [String] = []
    public var hidden = 0
    public var held: Bool { cls == "held" }
  }

  /// His second confirmation of a held verdict, made only by the screen that showed him why it held
  /// (`confirmHeld`): `sendOwner` signs `second: true` with one for this very verdict and refuses a held one without.
  public struct HeldConfirmation: Sendable, Equatable {
    let verdictSHA: String
    fileprivate init(verdictSHA: String) { self.verdictSHA = verdictSHA }
  }

  /// The confirmation screen's "Send anyway", after it showed the held reason: nil for a verdict that did not hold.
  public func confirmHeld(_ v: Verdict) -> HeldConfirmation? { v.held ? HeldConfirmation(verdictSHA: v.sha) : nil }

  /// The verdict of an owner body, once draft-check signed it.
  public func verdict(_ c: AskCard, body: String) async -> Verdict? {
    guard let v = try? await get("api/v1/asks/\(c.ask)/check"), ledger.state != nil,
      let o = v["verdict"].flatMap({ ComponentSig.verify(signed: $0, kind: "verdict", components: ledger.pinnedComponents.filter { $0.key == "draft-check" }) }),
      o["body_sha256"]?.string == (try? AskCard.textSHA(body)), let cls = o["class"]?.string, let sha = try? Bytes.dhash(o)
    else { return nil }
    var out = Verdict(cls: cls, sha: sha)
    if let sealed = o["detail"]?.string, let seed = device.auditSeed(), let plain = try? Seal.open(seed: seed, purpose: "verdict", sealed),
      let d = try? DCBOR.decode(plain) {
      out.names = d["names"]?.array?.compactMap(\.string) ?? []
      out.contours = d["contours"]?.array?.compactMap(\.string) ?? []
      out.hidden = Int(d["hidden"]?.int ?? 0)
    }
    return out
  }

  /// Sends an owner body after its check (one card, signed alone). A failed verdict is never sent; a held one only
  /// with his confirmation of that verdict, and then with `second: true`.
  public func sendOwner(_ c: AskCard, body: String, verdict v: Verdict, confirmation: HeldConfirmation? = nil, sentence: Bool = false) async {
    guard v.cls != "failed" else { return }
    if v.held, confirmation?.verdictSHA != v.sha { return }
    guard let ha = ledger.heads["approvers"],
      let leaves = try? c.decisionLeaves(kind: sentence ? .template : .owner, body: body, check: v.sha, second: v.held, sentence: sentence,
                                         headsApprovers: ha)
    else { return }
    await signedWrite(op: Self.decideOp(cards: 1), leaves: leaves, path: "api/v1/asks/decisions", kind: .decide, target: c.ask, reason: word("send"))
    await loadAsks()
  }
}
