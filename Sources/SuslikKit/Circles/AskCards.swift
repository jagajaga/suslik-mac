import CirclesCore
import Foundation

/// One card of Asks after this device checked it (spec §8.2 "Cards are signed by desk-core", §15.2): desk-core's
/// signature against the key in the genesis, the asker's passkey assertion against a credential the `askers` chain
/// holds for that asker, the parse against desk-llm-proxy's key, the flag statement against the day signer's, the
/// receipt against desk-gate's, and the person bound to the asker by an owner-signed invite. A card that fails any of
/// these is shown as failed and offers nothing but Deny. "Ready" is worked out here from the signed inputs, whatever the
/// server's `ready` says.
public struct AskCard: Identifiable, Sendable {
  public enum Check: Equatable, Sendable {
    case ok
    /// A card of a protocol version this app does not know: "Update the app to decide this card".
    case update
    case failed(String)
  }

  public struct Part: Equatable, Sendable {
    public var n: Int
    public var intent: String
    public var from: String?
    public var to: String?
    public var slotStart: String?
    public var slotMinutes: Int?
    public var precision: String
    public var draft: Bool
    public var reason: String?
    public var quote: Bool { ["recommendation", "preference", "status"].contains(intent) || precision == "quotable" }
  }

  public struct Risk: Equatable, Sendable {
    public var code: String
    public var dates: [String]
    public var blocking: Bool
  }

  public var id: String { ask }
  public let item: Value
  public let obj: Value
  public let cardSHA256: String
  public let check: Check
  public let ask: String
  public let asker: String
  public let person: String
  public let circle: String?
  public let channel: String
  public let question: String
  public let questionAsk: Value
  public let askSHA256: String
  public let ownerOnly: Bool
  public let lang: String
  public let parts: [Part]
  public let body: String?
  public let bodyLang: String?
  public let preview: String?
  public let previewLang: String?
  public let risks: [Risk]
  public let state: String
  public let receivedAt: Int64
  public let expiresAt: Int64
  /// Machine translations from the signed parse (shown inside the question's component, labelled).
  public let translations: [String]
  /// Whether the asker chose "No AI reads this" (no parse).
  public let noAI: Bool
  /// What the day signer says about the days the drafted answer tells: true, something on them is hidden, new, not sorted
  /// yet or can't be read now; false, nothing is. nil without a statement that counts (its own signature, this person, every told day, not
  /// run out): then the draft is still being checked and can't be sent (`draftMayGo`). Only this says so, never the
  /// card's own `risk`.
  public let flag: Bool?
  /// Until when that statement holds (the day signer writes one for two hours, `not_after`); nil without one. After
  /// that the card is no longer ready, and desk-core draws it again at its next look; nothing about it failed.
  public let flagUntil: Int64?
  /// The first and the last day that statement speaks of (at least every told day); empty without one that holds.
  public let flagDays: [String]
  /// Whether the drafted answer tells any days at all: one that tells none needs no statement.
  public let tellsDays: Bool
  public let deviceConfirmed: Bool
  /// The key hash of the phone whose passkey signed this question (the askers chain's device it verified under); nil
  /// when none did. "Confirm it's {person}" on the card is about this phone.
  public let askedWith: String?
  public let answeredBefore: Bool
  public let widen: Value?
  /// Worked out here (§8.4); `readyWhyNot` is the ready code of the first rule that failed.
  public let ready: Bool
  public let readyCode: String
  /// What Suslik wrote for this question (PROTOCOL.md §10 `suggestion`, suslik#245), verified as the drafter signed it
  /// for this very ask and asker; nil when the card carries none.
  public let suggestion: Suggestion?
  /// The server's extras, never trusted for anything that leaves: the previous ask, the decision's progress, learned.
  public var previous: Value? { item["previous"].flatMap { $0.isNull ? Value?.none : $0 } }
  public var decided: Value? { item["decided"].flatMap { $0.isNull ? Value?.none : $0 } }
  /// Whether the ask has its answer: on its way, held, or sent. One taken back, or refused on its way (a card that
  /// changed), is open again, and desk-core still sends the old decision beside it ("undone", "changed"): that one is
  /// answered anew.
  public var hasAnswer: Bool { Self.hasAnswer(decided) }
  static func hasAnswer(_ d: Value?) -> Bool { ["queued", "undoing", "suspended", "cosign", "sent"].contains(d?["state"]?.string) }
  /// desk-core's line about a decided answer. It may come as the word list has it ("Will send at {time}"); the time is
  /// `slot_at`, which is null until desk-gate reports when the answer goes out: then only a line without one is shown.
  public static func decidedLine(_ d: Value, locale: Locale = .autoupdatingCurrent) -> String? {
    ServerLine.filled(d, d["slot_at"]?.int.map { ["time": When.time(Date(timeIntervalSince1970: Double($0) / 1000), locale: locale)] } ?? [:])
  }
  /// An answer can be taken back until desk-gate has sent it, whether or not its time is known.
  public var canUndo: Bool { Self.canUndo(decided) }
  /// A decided answer held back because a part of the server has not read his changes: its line says which.
  public var answerWaits: Bool { decided?["waits_for"]?.array?.isEmpty == false }
  static func canUndo(_ d: Value?) -> Bool { hasAnswer(d) && (d?["state"]?.string ?? "sent") != "sent" }
  public var learned: Value? { item["learned"].flatMap { $0.isNull ? Value?.none : $0 } }
  public var nameHint: String? { item["names"]?["person"]?.string }
  /// An answer desk-core proposes beside the card's own body: "Send the parts I can answer" (its drafted parts alone) or
  /// the polite no. Its sheet shows exactly this text, the preview and the parts left out, and Send signs exactly it
  /// (spec §8.2 "The app signs only what it shows").
  public struct Proposal: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case partial, refusal }
    public let kind: Kind
    public let text: String
    public let preview: String
    /// Partial: the parts it answers, and the ones it leaves out.
    public let answered: [Part]
    public let leftOut: [Part]
    public var id: String { kind.rawValue }
    /// Whether the text may be signed as it is: no hidden or look-alike characters (BodyCheck), in it or its preview.
    public var sound: Bool { BodyCheck.refusal(text) == nil && BodyCheck.refusal(preview) == nil }
  }

  /// Parts as a decision names them: each by its number alone.
  static func named(_ parts: [Part]) -> [Value] { parts.map { .object(["n": .int(Int64($0.n))]) } }

  /// The intents whose answer tells something about days: free or busy, plans, a meeting, where he is (render.told_days).
  static let tellingIntents: Set<String> = ["availability", "plans", "meeting_request", "whereabouts"]

  /// The first and the last day the drafted parts tell: what the day signer's statement must cover.
  static func told(_ parts: [Part]) -> (from: String, to: String)? {
    let days = parts.filter { $0.draft && tellingIntents.contains($0.intent) && $0.from != nil && $0.to != nil }
    guard let from = days.compactMap(\.from).min(), let to = days.compactMap(\.to).max() else { return nil }
    return (from, to)
  }

  /// Whether the answer as drafted may be sent, whole, in part or with a sentence under it: it tells no days, or the day
  /// signer has looked at them. His own words and the polite no tell none of ours and always may.
  public var draftMayGo: Bool { !tellsDays || flag != nil }

  /// Their person is on hold: the card's own reason says it, as a held card has no parts.
  public var onHold: Bool { readyCode == "hold" || parts.contains { $0.reason == "hold" } }

  /// The risks as the screens say them: the day signer's warning with its days from the statement, never from the card's
  /// own list.
  public var saidRisks: [Risk] {
    (blocking ? [Risk(code: "blocking_run", dates: flagDays, blocking: true)] : []) + risks.filter { $0.code != "blocking_run" }
  }

  /// Whether [o] shows him the same answer to the same question, from the same person on the same device and channel: a
  /// card drawn again with nothing new on it.
  public func saysTheSame(as o: AskCard) -> Bool {
    body == o.body && preview == o.preview && parts == o.parts && askSHA256 == o.askSHA256
      && asker == o.asker && person == o.person && channel == o.channel && state == o.state && check == o.check
      && flag == o.flag && saidRisks == o.saidRisks && suggestion == o.suggestion
  }

  /// The server's [kind] proposal on this card; nil when it sent none, or one whose parts are not exactly the card's own
  /// drafted ones (`partial.parts`, each `{n}` alone).
  public func proposal(_ kind: Proposal.Kind) -> Proposal? {
    // neither the parts nor the polite no goes to a phone the log has not confirmed (awaitsConfirm)
    if awaitsConfirm { return nil }
    switch kind {
    case .partial:
      let drafted = parts.filter(\.draft)
      guard someDrafts, let p = item["partial"], let text = p["text"]?.string,
        p["parts"]?.array == Self.named(drafted)
      else { return nil }
      return Proposal(kind: kind, text: text, preview: p["preview"]?.string ?? text, answered: drafted, leftOut: parts.filter { !$0.draft })
    case .refusal:
      guard let r = item["refusal"], let text = r["text"]?.string else { return nil }
      return Proposal(kind: kind, text: text, preview: r["preview"]?.string ?? text, answered: [], leftOut: [])
    }
  }
  public var verified: Bool { check == .ok }
  public var blocking: Bool { flag == true }
  public var hasAllDrafts: Bool { body != nil && parts.allSatisfy(\.draft) }
  public var someDrafts: Bool { parts.contains(where: \.draft) && parts.contains { !$0.draft } }

  /// The inputs a check needs from the verified chains and the askers answer.
  public struct Context: Sendable {
    public var ledger: CirclesLedger
    /// cred_sha256 -> cred_pub, from `GET /api/v1/askers` (only used where sha256(cred_pub) is that hash).
    public var credPubs: [String: String]
    public var host: String?
    public var today: String
    public var now: Int64
    public var ttlMs: Int64 = 7 * 86_400_000
    public init(ledger: CirclesLedger, credPubs: [String: String], host: String?, today: String, now: Int64) {
      self.ledger = ledger
      self.credPubs = credPubs
      self.host = host
      self.today = today
      self.now = now
    }
  }

  public init(item: Value, context ctx: Context) {
    self.item = item
    let signed = item["card"] ?? .null
    let o = signed["obj"] ?? .null
    obj = o
    cardSHA256 = (try? Bytes.dhash(o)) ?? ""
    ask = o["ask"]?.string ?? ""
    asker = o["asker"]?.string ?? ""
    person = o["person"]?.string ?? ""
    circle = o["circle"]?.string
    channel = o["channel"]?.string ?? "link"
    let q = o["question"] ?? .null
    questionAsk = q["ask"] ?? .null
    question = questionAsk["text"]?.string ?? ""
    ownerOnly = questionAsk["owner_only"]?.bool ?? false
    lang = questionAsk["lang"]?.string ?? ""
    askSHA256 = q["ask_sha256"]?.string ?? ""
    parts = (o["parts"]?.array ?? []).map { p in
      Part(n: Int(p["n"]?.int ?? 0), intent: p["intent"]?.string ?? "other", from: p["range"]?["from"]?.string, to: p["range"]?["to"]?.string,
           slotStart: p["slot"]?["start"]?.string, slotMinutes: p["slot"]?["minutes"]?.int.map(Int.init),
           precision: p["precision"]?.string ?? "none", draft: p["status"]?.string == "draft", reason: p["reason"]?.string)
    }
    let b = o["body"].flatMap { $0.isNull ? Value?.none : $0 }
    body = b?["text"]?.string
    bodyLang = b?["lang"]?.string
    preview = b?["preview"]?.string
    previewLang = b?["preview_lang"]?.string
    risks = (o["risk"]?.array ?? []).map { Risk(code: $0["code"]?.string ?? "", dates: $0["dates"]?.array?.compactMap(\.string) ?? [], blocking: $0["blocking"]?.bool ?? false) }
    state = o["state"]?.string ?? "open"
    receivedAt = o["received_at"]?.int ?? 0
    expiresAt = o["expires_at"]?.int ?? 0
    widen = o["widen"].flatMap { $0.isNull ? Value?.none : $0 }

    let comps = ctx.ledger.pinnedComponents
    let qa = q["ask"] ?? .null, cardHash = cardSHA256
    var failure: String?
    var parse: Value?
    var said: Bool?
    var flagEnd: Int64?
    var flagSpan: [String] = []
    var answered = false
    var confirmed = false
    var with: String?
    func fail(_ s: String) { if failure == nil { failure = s } }

    if o["v"]?.int != 1 || o["k"]?.string != "card" {
      check = o["v"]?.int.map { $0 > 1 } == true ? .update : .failed("not a card")
    } else {
      // desk-core's signature, against the key the genesis (or a verified component.add) holds
      if !Self.isDeskCores(signed, components: comps) {
        fail("card signature")
      }
      if item["card_sha256"]?.string.map({ $0 != cardHash }) == true { fail("card hash") }
      // the answer and its preview as they would be signed: nothing hidden in them
      if let text = b?["text"]?.string, [text, b?["preview"]?.string ?? text].contains(where: { BodyCheck.refusal($0) != nil }) { fail("body") }
      // the question, as the asker signed it
      if (try? Asker.askSHA256(questionAsk)) != askSHA256 { fail("question hash") }
      // the person this asker was invited for, by an owner-signed record
      if ctx.ledger.person(ofAsker: asker) != person { fail("asker not bound to this person") }
      if channel == "link" {
        let devices = ctx.ledger.devices(asker).filter { $0.value != .revoked }
        let assertion = q["assertion"] ?? .null
        with = devices.keys.sorted().first { h in
          guard let pub = ctx.credPubs[h], (try? Asker.credentialHash(pub)) == h else { return false }
          return Asker.verifyAssertion(assertion, ask: qa, credPub: pub, host: ctx.host, now: ctx.now, ttlMs: ctx.ttlMs) == nil
        }
        let ok = with != nil
        if !ok { fail("asker assertion") }
        // confirmed is the state of the very phone that signed it: its key hashes to the one the log names
        confirmed = with.map { devices[$0] == .confirmed } ?? false
      } else {
        fail("channel")  // peers (phase 4) are not built yet
      }
      // the parse, signed by desk-llm-proxy over this very ask
      if let p = o["parse"], !p.isNull {
        if let po = ComponentSig.verify(signed: p, kind: "parse", components: comps.filter { $0.key == "desk-llm-proxy" }),
          po["ask_sha256"]?.string == askSHA256
        {
          parse = po
        } else {
          fail("parse signature")
        }
      }
      // the flag statement: one that isn't the day signer's, or is about someone else, is a failed check. One that
      // doesn't cover every told day says nothing about this answer, and one past its two hours no longer does: the
      // answer as drafted then waits for the next, and nothing failed
      if let f = o["flag"], !f.isNull {
        if let fo = ComponentSig.verify(signed: f, kind: "flags", components: comps.filter { $0.key == "day-signer" }), fo["k"]?.string == "flags",
          fo["person"]?.string == person, let from = fo["from"]?.string, let to = fo["to"]?.string, let until = fo["not_after"]?.int,
          let says = fo["flag"]?.bool
        {
          if let told = Self.told(parts), from <= told.from, told.to <= to { (said, flagEnd, flagSpan) = (says, until, [from, to]) }
        } else {
          fail("flag signature")
        }
      }
      // the sender's receipt: "not the person's first answered ask"
      if let r = item["receipt"], !r.isNull,
        let ro = ComponentSig.verify(signed: r, kind: "receipt", components: comps.filter { $0.key == "desk-gate" }), ro["person"]?.string == person
      {
        answered = true
      }
      check = failure.map(Check.failed) ?? .ok
    }
    translations = parse?["translations"]?.array?.compactMap { $0["text"]?.string } ?? []
    suggestion = Suggestion.read(o["suggestion"], components: comps.filter { $0.key == "desk-llm-proxy" }, askSHA256: askSHA256, asker: asker)
    noAI = ownerOnly && parse == nil
    flagUntil = flagEnd
    let flagOver = flagEnd.map { $0 <= ctx.now } ?? false
    let days = Self.told(parts) != nil
    tellsDays = days
    flag = flagOver ? nil : said
    flagDays = flagOver ? [] : flagSpan
    deviceConfirmed = confirmed
    askedWith = with
    answeredBefore = answered

    // ready (§8.4), from the signed inputs only
    var code = "ready"
    let policy = circle.flatMap { ctx.ledger.policy($0) }
    let parseRanges = (parse?["parse"]?["asks"]?.array ?? []).compactMap { a -> (String, String)? in
      guard let f = a["range"]?["from"]?.string, let t = a["range"]?["to"]?.string else { return nil }
      return (f, t)
    }
    if check != .ok { code = "no_draft" }
    else if ownerOnly { code = "owner_only" }
    else if !(body != nil && parts.allSatisfy(\.draft)) || parts.isEmpty { code = "no_draft" }
    // no Send for the draft: why comes before anything else about it
    else if days && said == nil { code = "checking" }
    else if days && flagOver { code = "stale" }
    else if said == true { code = "blocking" }
    else if !confirmed { code = "unconfirmed" }
    // without the sender's receipt only desk-core's own word says it is the first; a card that doesn't say so is still
    // checked on its own
    else if !answered { code = risks.contains { $0.code == "first_ask" } ? "first_ask" : "blocking" }
    else if parts.contains(where: { p in p.from.map { $0 <= ctx.today } == true && p.to.map { ctx.today <= $0 } == true }) { code = "today" }
    else if parts.contains(where: \.quote) && policy?.quotesAuto != true { code = "quote" }
    else if parts.contains(where: { p in
      guard let f = p.from, let t = p.to else { return false }
      return !parseRanges.contains { $0.0 <= f && t <= $0.1 }
    }) { code = "no_draft" }
    // a suspended asker's card is held before anything else (§8.4), from the askers chain verified here
    if check == .ok, ctx.ledger.askerSuspended(asker) { code = "suspended" }
    if check == .ok { code = Self.held(code, by: o["ready_reason"]?.string) }
    readyCode = code
    ready = code == "ready" && state == "open"
  }

  /// What only desk-core can see, taken from its ready_reason as given and in its order (§8.4): a hold, the budget or a
  /// suspension, or his own text the draft check held (check_held), before any other reason; no first-answer proof yet (no_approval) after the checks the app makes
  /// itself, so only over ready, today and quote. Each only ever holds a card back: no server reason readies one.
  public static func held(_ own: String, by server: String?) -> String {
    guard let r = server else { return own }
    if ["hold", "over_budget", "suspended", "check_held"].contains(r) { return r }
    if r == "no_approval", ["ready", "today", "quote"].contains(own) { return r }
    // why there is no draft: the model could not be reached (desk-core asks it again by itself), or gave up on this one
    if ["unread", "unreadable"].contains(r), own == "no_draft" { return r }
    return own
  }

  // MARK: the decision (PROTOCOL.md §10): two leaves, a page leaf for the asker page and a sender leaf

  public enum Kind: String, Sendable { case template, owner, refusal }

  /// body_sha256 and preview_sha256 (PR jagajaga/suslik#126): dhash({"text": T}).
  public static func textSHA(_ t: String) throws -> String { try Bytes.dhash(["text": .text(t)]) }

  /// A card counts only when desk-core signed it as itself, never under another component's key, valid as that may be.
  static func isDeskCores(_ signed: Value, components: [String: String]) -> Bool {
    signed["by"]?.string == "desk-core" && ComponentSig.verify(signed: signed, kind: "card", components: components.filter { $0.key == "desk-core" }) != nil
  }

  /// What he decided to send.
  public enum Decision: Equatable, Sendable {
    /// The card's own body, as drafted.
    case drafted
    /// His own words instead of it (Edit), checked by draft-check.
    case owner(String)
    /// "Add a sentence": the body as drafted with his sentence under it; draft-check read the sentence alone.
    case sentence(String)
    /// "Send the parts I can answer" or the polite no, as its sheet showed it.
    case proposal(Proposal)
  }

  /// A template answer with his sentence under it, as the sender puts them together (render.with_sentence).
  public static func withSentence(_ template: String, _ sentence: String) -> String { template + "\n\n" + sentence }

  /// The text that goes out for [d] and its preview in his language: what the screens show and what is hashed. Throws for
  /// one that is not there, or that holds a character the canonical form never lets through.
  public func texts(_ d: Decision) throws -> (text: String, preview: String) {
    let out: (text: String, preview: String)
    switch d {
    case .drafted, .sentence:
      guard let body else { throw ProtoError("no template body") }
      out = if case .sentence(let s) = d { (Self.withSentence(body, s), Self.withSentence(preview ?? body, s)) } else { (body, preview ?? body) }
    case .owner(let t): out = (t, t)
    case .proposal(let p):
      guard proposal(p.kind) == p else { throw ProtoError("not this card's proposal") }
      out = (p.text, p.preview)
    }
    guard BodyCheck.refusal(out.text) == nil, BodyCheck.refusal(out.preview) == nil else { throw ProtoError("a character that may not be sent") }
    return out
  }

  /// Whether the drafted answer with [sentence] under it is longer than an answer may be.
  public func tooLong(with sentence: String) -> Bool {
    body.map { b in [b, preview ?? b].contains { Self.withSentence($0, sentence).unicodeScalars.count > BodyCheck.longest } } ?? false
  }

  /// The leaves for sending this card as [d]. [check], [second]: draft-check's verdict on his own words, and his second
  /// confirmation of a held one. [widen]: the hash of a `policy.widen` change leaf in the same envelope (Remember).
  public func decisionLeaves(_ d: Decision = .drafted, check: String? = nil, second: Bool = false, widen widenHash: String? = nil,
                             headsApprovers: String) throws -> [Value] {
    // nothing goes to a phone the verified log has not confirmed, by any path (awaitsConfirm), whatever the ready code;
    // a card that does not verify has no Send of any kind before it gets here
    guard !awaitsConfirm else { throw ProtoError("unconfirmed: the phone that asked is not confirmed") }
    let t = try texts(d)
    let telling = switch d {
    case .drafted, .sentence: tellsDays
    case .proposal(let p): p.kind == .partial && tellsDays
    case .owner: false
    }
    guard !telling || flag != nil else { throw ProtoError("its days are still being checked") }
    let kind: Kind, own: String?, sent: [Value]?
    switch d {
    case .drafted: (kind, own, sent) = (.template, nil, nil)
    case .owner(let s): (kind, own, sent) = (.owner, s, nil)
    case .sentence(let s):
      guard !s.isEmpty, BodyCheck.refusal(s) == nil else { throw ProtoError("no sentence") }
      (kind, own, sent) = (.template, s, nil)
    case .proposal(let p):
      (kind, own, sent) = p.kind == .refusal ? (.refusal, nil, nil) : (.template, nil, Self.named(p.answered))
    }
    let to: Value = ["channel": .text(channel), "asker": .text(asker), "person": .text(person)]
    return try Self.decisionPair(ask: ask, askSHA256: askSHA256, kind: kind.rawValue, cardSHA256: cardSHA256, to: to,
                                 bodySHA256: try Self.textSHA(t.text), previewSHA256: try Self.textSHA(t.preview), headsApprovers: headsApprovers,
                                 body: own, check: check, second: second, parts: sent, flagged: telling && blocking, widen: widenHash)
  }

  /// One decision's two leaves, as desk-core and the senders take them (frontdesk/PROTOCOL.md, envelope.json): the page
  /// leaf exactly `{t, salt, ask, ask_sha256, body_sha256, to, heads_approvers}` (any other key, or none of `ask`, is
  /// refused), and the sender leaf naming it by its hash. [salts] are fresh unless a test gives the vector's.
  public static func decisionPair(ask: String, askSHA256: String, kind: String, cardSHA256: String, to: Value, bodySHA256: String,
                                  previewSHA256: String, headsApprovers: String, body: String? = nil, check: String? = nil, second: Bool = false,
                                  parts: [Value]? = nil, flagged: Bool = false, widen: String? = nil,
                                  salts: (page: String, sender: String) = (Bytes.salt(), Bytes.salt())) throws -> [Value] {
    let page: Value = ["t": "decision.page", "salt": .text(salts.page), "ask": .text(ask), "ask_sha256": .text(askSHA256),
                       "body_sha256": .text(bodySHA256), "to": to, "heads_approvers": .text(headsApprovers)]
    var sender: [String: Value] = [
      "t": "decision.sender", "salt": .text(salts.sender), "ask": .text(ask), "ask_sha256": .text(askSHA256), "do": "send",
      "kind": .text(kind), "card_sha256": .text(cardSHA256), "to": to, "body_sha256": .text(bodySHA256),
      "preview_sha256": .text(previewSHA256), "page_leaf": .text(Bytes.hex(try Envelope.leafHash(page))),
    ]
    if let body { sender["body"] = ["text": .text(body)] }
    if let check { sender["check"] = .text(check) }
    if second { sender["second"] = true }
    if let parts { sender["parts"] = .array(parts) }
    // a card with a blocking flag is signed alone, and says so
    if flagged { sender["flagged"] = true }
    if let widen { sender["widen"] = .text(widen) }
    return [page, .object(sender)]
  }
}

extension CirclesModel {
  /// The parts an answer leaves out, as the card lists them: one group per intent ("When I'm free"), in the parts' order,
  /// a line per part, its asked days and why through desk-core's reason.onDays ("Sat 2 Jan: This is at night for you").
  /// The days are exactly the part's asked range, never worked out; a part that asks no days says why alone. On a card
  /// held as a whole ([hold]) its status line says the hold once, so a part held has no line of its own.
  public func leftOutGroups(_ parts: [AskCard.Part], hold: Bool = false, person: String) -> [(intent: String, lines: [String])] {
    var out: [(intent: String, lines: [String])] = []
    for p in parts {
      let head = local.intent(p.intent)
      let i = out.firstIndex { $0.intent == head } ?? { out.append((head, [])); return out.count - 1 }()
      if hold && p.reason == "hold" { continue }
      out[i].lines.append(onDays(p, local.reason(p.reason ?? "other", person: person)))
    }
    return out
  }

  /// The Send sheet's lines for the parts its answer leaves out: one a part, titled by its asked days and its kind
  /// ("Sat 2 Jan: When I'm free"; the kind alone for a part with no days), with desk-core's "Left out" under it.
  public func leftOutLines(_ parts: [AskCard.Part]) -> [(title: String, detail: String)] {
    parts.map { (onDays($0, local.intent($0.intent)), word("leftOut")) }
  }

  /// [text] about [p]'s asked days, in desk-core's words (reason.onDays): "Sat 2 Jan: This is at night for you"; [text]
  /// alone when the part asks no days.
  public func onDays(_ p: AskCard.Part, _ text: String) -> String {
    guard let days = askedDays(p.from, p.to) else { return text }
    return word("reason.onDays").replacingOccurrences(of: "{days}", with: days).replacingOccurrences(of: "{reason}", with: text)
  }

  /// A part's asked range (YYYY-MM-DD, both ends in) in desk-core's date words: "Sat 2 Jan", "Sat 2 Jan–Mon 4 Jan",
  /// "сб, 2 янв"; each day one unit a line never breaks inside. nil when it names no day.
  public func askedDays(_ from: String?, _ to: String?) -> String? {
    guard let a = day(from) else { return nil }
    guard let to, to != from, let b = day(to) else { return a }
    return word("date.range").replacingOccurrences(of: "{from}", with: a).replacingOccurrences(of: "{to}", with: b)
  }

  /// One YYYY-MM-DD day in desk-core's words (date.weekday_day); nil for anything else.
  func day(_ iso: String?) -> String? {
    guard let p = iso?.split(separator: "-", omittingEmptySubsequences: false).map({ Int($0) }), p.count == 3,
          let y = p[0], let m = p[1], let d = p[2] else { return nil }
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    guard let date = c.date(from: DateComponents(year: y, month: m, day: d)), c.component(.day, from: date) == d,
          c.component(.month, from: date) == m else { return nil }
    let iso = (c.component(.weekday, from: date) + 5) % 7 + 1   // Calendar's 1 = Sunday; desk-core's 1 = Monday
    let w = word("date.weekday_day").replacingOccurrences(of: "{weekday}", with: word("date.weekday.\(iso)"))
      .replacingOccurrences(of: "{day}", with: String(d)).replacingOccurrences(of: "{month}", with: word("date.month.\(m)"))
    return When.unbreakable(w)
  }
}
