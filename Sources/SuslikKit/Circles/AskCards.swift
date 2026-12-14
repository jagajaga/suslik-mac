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
  public let flagVerifiedClear: Bool
  public let deviceConfirmed: Bool
  public let answeredBefore: Bool
  public let widen: Value?
  /// Worked out here (§8.4); `readyWhyNot` is the ready code of the first rule that failed.
  public let ready: Bool
  public let readyCode: String
  /// The server's extras, never trusted for anything that leaves: the previous ask, the decision's progress, learned.
  public var previous: Value? { item["previous"].flatMap { $0.isNull ? Value?.none : $0 } }
  public var decided: Value? { item["decided"].flatMap { $0.isNull ? Value?.none : $0 } }
  public var learned: Value? { item["learned"].flatMap { $0.isNull ? Value?.none : $0 } }
  public var nameHint: String? { item["names"]?["person"]?.string }
  /// "Send the parts I can answer": the drafted parts as one template body, with the parts it keeps.
  public var partial: (parts: [Value], text: String, preview: String)? {
    guard let p = item["partial"], let t = p["text"]?.string, let parts = p["parts"]?.array else { return nil }
    return (parts, t, p["preview"]?.string ?? t)
  }
  /// The polite no: the language pack's refusal, with the owner-language preview, re-rendered by the sender.
  public var refusal: (text: String, preview: String)? {
    guard let r = item["refusal"], let t = r["text"]?.string else { return nil }
    return (t, r["preview"]?.string ?? t)
  }
  public var verified: Bool { check == .ok }
  public var blocking: Bool { risks.contains { $0.blocking } }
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
    var flagClear = false
    var answered = false
    var confirmed = false
    func fail(_ s: String) { if failure == nil { failure = s } }

    if o["v"]?.int != 1 || o["k"]?.string != "card" {
      check = o["v"]?.int.map { $0 > 1 } == true ? .update : .failed("not a card")
    } else {
      // desk-core's signature, against the key the genesis (or a verified component.add) holds
      if ComponentSig.verify(signed: signed, kind: "card", components: comps.filter { $0.key == "desk-core" }) == nil || signed["by"]?.string != "desk-core" {
        fail("card signature")
      }
      if item["card_sha256"]?.string.map({ $0 != cardHash }) == true { fail("card hash") }
      // the question, as the asker signed it
      if (try? Asker.askSHA256(questionAsk)) != askSHA256 { fail("question hash") }
      // the person this asker was invited for, by an owner-signed record
      if ctx.ledger.person(ofAsker: asker) != person { fail("asker not bound to this person") }
      if channel == "link" {
        let devices = ctx.ledger.devices(asker).filter { $0.value != .revoked }
        let assertion = q["assertion"] ?? .null
        let ok = devices.keys.contains { h in
          guard let pub = ctx.credPubs[h], (try? Asker.credentialHash(pub)) == h else { return false }
          return Asker.verifyAssertion(assertion, ask: qa, credPub: pub, host: ctx.host, now: ctx.now, ttlMs: ctx.ttlMs) == nil
        }
        if !ok { fail("asker assertion") }
        confirmed = ok && devices.contains { h, s in
          s == .confirmed && ctx.credPubs[h].flatMap { pub in
            Asker.verifyAssertion(assertion, ask: qa, credPub: pub, host: ctx.host, now: ctx.now, ttlMs: ctx.ttlMs) == nil ? pub : nil
          } != nil
        }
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
      // the flag statement: only a verified, explicit "no flag" pre-ticks
      if let f = o["flag"], !f.isNull {
        if let fo = ComponentSig.verify(signed: f, kind: "flags", components: comps.filter { $0.key == "day-signer" }), fo["person"]?.string == person,
          (fo["not_after"]?.int ?? 0) > ctx.now
        {
          flagClear = fo["flag"]?.bool == false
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
    noAI = parse == nil && o["parse"]?.isNull != false
    flagVerifiedClear = flagClear
    deviceConfirmed = confirmed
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
    else if risks.contains(where: \.blocking) || !flagClear { code = "blocking" }
    else if !confirmed { code = "unconfirmed" }
    else if !answered { code = "first_ask" }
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
    return own
  }

  // MARK: the decision (PROTOCOL.md §10): two leaves, a page leaf for the asker page and a sender leaf

  public enum Kind: String, Sendable { case template, owner, refusal }

  /// body_sha256 and preview_sha256 (PR jagajaga/suslik#126): dhash({"text": T}).
  public static func textSHA(_ t: String) throws -> String { try Bytes.dhash(["text": .text(t)]) }

  /// The leaves for sending this card as [kind]. [parts]: "Send the parts I can answer" or Adjust; [widen]: the hash of
  /// a `policy.widen` change leaf in the same envelope (Remember).
  /// [partial]: "Send the parts I can answer" (the card's `partial` body and its part list). [sentence]: "Add a
  /// sentence", a template decision carrying the whole checked body (template part plus his sentence) and its check.
  public func decisionLeaves(kind: Kind = .template, body overrideBody: String? = nil, check: String? = nil, second: Bool = false,
                             parts sendParts: [Value]? = nil, partial usePartial: Bool = false, sentence: Bool = false,
                             widen widenHash: String? = nil, headsApprovers: String) throws -> [Value] {
    let text: String, previewText: String
    var parts = sendParts
    switch kind {
    case .template where usePartial:
      guard let p = partial else { throw ProtoError("no partial body") }
      (text, previewText, parts) = (p.text, p.preview, p.parts)
    case .template where sentence:
      guard let overrideBody else { throw ProtoError("no body") }
      (text, previewText) = (overrideBody, overrideBody)
    case .template:
      guard let body else { throw ProtoError("no template body") }
      (text, previewText) = (body, preview ?? body)
    case .owner:
      guard let overrideBody else { throw ProtoError("no body") }
      (text, previewText) = (overrideBody, overrideBody)
    case .refusal:
      guard let r = refusal else { throw ProtoError("no refusal") }
      (text, previewText) = (r.text, r.preview)
    }
    let to: Value = ["channel": .text(channel), "asker": .text(asker), "person": .text(person)]
    return try Self.decisionPair(ask: ask, askSHA256: askSHA256, kind: kind.rawValue, cardSHA256: cardSHA256, to: to,
                                 bodySHA256: try Self.textSHA(text), previewSHA256: try Self.textSHA(previewText), headsApprovers: headsApprovers,
                                 body: kind == .owner || sentence ? text : nil, check: check, second: second, parts: parts, flagged: blocking, widen: widenHash)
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
