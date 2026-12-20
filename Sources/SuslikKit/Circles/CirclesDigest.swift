import CirclesCore
import CryptoKit
import Foundation

/// A calendar, trip, new-event or lapsed-mark question from the digest (spec §7.4, §8.5): signed by the component
/// that wrote it (`{v, k: "digest", id, kind, seq, sealed_sha256}`, kind `digest`), sealed to the audit key. desk-core
/// relays it and cannot read it; the words are inside the seal, written by that component from the language pack.
public struct DigestQuestion: Identifiable, Sendable, Equatable {
  public struct Answer: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    /// Exactly the change this answer signs: `{chain, op, obj, body}`.
    public let change: Value
  }

  public let id: String
  public let kind: String
  public let from: String
  public let seq: Int64
  public let text: String
  public let detail: String?
  /// A "calendar" question's calendar, by name (a question that does not name one is refused); nil for any other kind.
  public let name: String?
  public let answers: [Answer]
  /// "Seen all": one entry per signed item, in the signed order; empty for any other kind.
  public let entries: [Entry]

  /// One calendar change "Seen all" signs, as its row is drawn: what happened to the event, when it is, and its title
  /// (nil exactly for a removed one: the day signer keeps no titles).
  public struct Entry: Identifiable, Sendable, Equatable {
    public let id: String
    public let kind: String
    public let label: String
    public let date: String
    public let time: String
    public let title: String?
  }

  /// The calendar a "calendar" question asks about (its hash), from the very change its answers sign.
  public var calendar: String? { kind == "calendar" ? answers.first?.change["body"]?["calendar"]?.string : nil }

  /// What became of a question the server relayed.
  public enum Opened: Sendable, Equatable {
    case question(DigestQuestion)
    /// Checked, and answered on this device already.
    case answered
    /// Checked, of a kind this app does not know: nothing to show and nothing to answer.
    case unknown
    /// It failed a check: the screen says so, and never what it claims.
    case refused
  }

  /// Checks the signature against the genesis key of [from], the sealed text against `sealed_sha256` (the hash of that
  /// text's own ASCII, as the signer wrote it: PROTOCOL.md §9), a sequence above the one this device answered that same
  /// question at, and opens the seal with the audit key.
  public static func open(_ q: Value, components: [String: String], auditSeeds: [Data], answered: [String: Int64]) -> Opened {
    guard let from = q["from"]?.string, ["day-signer", "desk-export"].contains(from), let item = q["item"], item["by"]?.string == from,
      let o = ComponentSig.verify(signed: item, kind: "digest", components: components.filter { $0.key == from }), o["k"]?.string == "digest",
      let sealed = q["sealed"]?.string, Bytes.hex(Bytes.sha256(Data(sealed.utf8))) == o["sealed_sha256"]?.string,
      let id = o["id"]?.string, !id.isEmpty, let seq = o["seq"]?.int, let kind = o["kind"]?.string
    else { return .refused }
    if seq <= answered[DigestMemory.key(from, id)] ?? -1 { return .answered }
    guard let plain = try? Seal.open(seeds: auditSeeds, purpose: "digest", sealed), let p = try? DCBOR.decode(plain), p["kind"]?.string == kind
    else { return .refused }
    guard CirclesModel.digestKinds.contains(kind) else { return .unknown }
    guard let text = OneLine.clean(p["text"]?.string), let answers = Self.answers(from: from, p) else { return .refused }
    // "seen": its entries are the list, drawn one row each; the prose detail, which could say otherwise, is not drawn
    return .question(DigestQuestion(
      id: id, kind: kind, from: from, seq: seq, text: text, detail: kind == "seen" ? nil : OneLine.clean(p["detail"]?.string),
      name: kind == "calendar" ? p["name"]?.string : nil, answers: answers,
      entries: kind == "seen" ? Self.entries(p["entries"], items: answers.first?.change["body"]?["items"]) ?? [] : []))
  }

  /// The answers of an opened question, only when each is exactly the change its signer builds for that kind
  /// (frontdesk/desk_digest.py); nil drops the whole question. A signer proposes and this device decides what it
  /// signs (spec §8.2 "The app signs only what it shows"), so a button never carries another change than its own:
  /// - the day signer's "calendar": three answers, each `calendar.classify` of one and the same calendar, as the class
  ///   the answer is named by;
  /// - the day signer's "seen": one answer, `calendar.seen` of the very list on screen, one entry for each item;
  /// - the export's "lapsed": one answer, `quote.mark` with `sha256: null`, which withdraws the mark.
  static func answers(from: String, _ p: Value) -> [Answer]? {
    guard let o = p.object, o["v"]?.int == 1, let kind = o["kind"]?.string,
      Set(o.keys) == Set(["v", "kind", "text", "detail", "answers"] + (kind == "seen" ? ["entries"] : kind == "calendar" ? ["name"] : [])),
      kind != "calendar" || OneLine.exact(o["name"]?.string) != nil, let text = o["text"]?.string, !text.isEmpty, o["detail"]?.string != nil, let list = o["answers"]?.array
    else { return nil }
    var out: [Answer] = []
    for a in list {
      guard let x = a.object, Set(x.keys) == ["id", "label", "change"], let id = x["id"]?.string, let label = x["label"]?.string,
        label.contains(where: { !$0.isWhitespace }), let c = x["change"]?.object, Set(c.keys) == ["chain", "op", "obj", "body"],
        let obj = c["obj"]?.string, let body = c["body"]?.object, !out.contains(where: { $0.id == id })
      else { return nil }
      let chain = c["chain"]?.string, op = c["op"]?.string
      let fits = switch (from, kind) {
      case ("day-signer", "calendar"):
        chain == "changes" && op == "calendar.classify" && Set(body.keys) == ["calendar", "class"] && Self.classes.contains(id)
          && body["class"]?.string == id && body["calendar"]?.string.map { Self.isHash($0) && obj == "calendar:\($0)" } == true
      case ("day-signer", "seen"):
        id == "seen_all" && chain == "changes" && op == "calendar.seen" && obj == "seen" && Set(body.keys) == ["items"]
          && Self.entries(o["entries"], items: body["items"]) != nil
      case ("desk-export", "lapsed"):
        id == "withdraw" && chain == "release" && op == "quote.mark" && Set(body.keys) == ["key", "sha256", "contours", "receivers"]
          && body["sha256"]?.isNull == true && body["key"]?.string.map { !$0.isEmpty && obj == "quote:\($0)" && text.contains($0) } == true
          && body["contours"]?.array?.allSatisfy { $0.string != nil } == true && Self.isReceivers(body["receivers"])
      default: false
      }
      guard fits else { return nil }
      out.append(Answer(id: id, label: label, change: x["change"]!))
    }
    switch kind {
    case "calendar": return Set(out.map(\.id)) == Self.classes && Set(out.map { $0.change["obj"] }).count == 1 ? out : nil
    default: return out.count == 1 ? out : nil
    }
  }

  static let classes: Set<String> = ["mine", "shared", "not_mine"]

  static func isHash(_ s: String) -> Bool { s.count == 64 && s.allSatisfy { "0123456789abcdef".contains($0) } }

  /// The rows of a "seen" question (PROTOCOL.md §9): one entry per signed item, in the same order, each naming its
  /// whole item (`[event id, updated, event_sha]`, or `[event id, "", ""]` for a removed event), no event twice, at most
  /// 200 of them, a title at most 200 characters long; nil for anything else, as he would sign what he was not shown. Both lists may be empty: the first "Seen all" of
  /// an empty calendar.
  static func entries(_ entries: Value?, items: Value?) -> [Entry]? {
    guard let entries = entries?.array, let items = items?.array, entries.count == items.count, items.count <= 200 else { return nil }
    var ids = Set<String>(), out: [Entry] = []
    for (e, i) in zip(entries, items) {
      guard let o = e.object, Set(o.keys) == ["item", "kind", "label", "date", "time", "title"], o["item"] == i,
        let t = i.array?.map(\.string), t.count == 3, let id = t[0], !id.isEmpty, let updated = t[1], let sha = t[2], ids.insert(id).inserted,
        let kind = o["kind"]?.string, kind == "removed" ? updated.isEmpty && sha.isEmpty : ["new", "changed"].contains(kind) && !updated.isEmpty && isHash(sha),
        let label = OneLine.exact(o["label"]?.string), let date = OneLine.exact(o["date"]?.string), let time = OneLine.exact(o["time"]?.string)
      else { return nil }
      let title = OneLine.exact(o["title"]?.string)
      guard kind == "removed" ? o["title"]?.isNull == true : title.map({ $0.unicodeScalars.count <= 200 }) == true else { return nil }
      out.append(Entry(id: id, kind: kind, label: label, date: date, time: time, title: title))
    }
    return out
  }

  /// A mark's receivers: circles and people by id, or none named.
  static func isReceivers(_ v: Value?) -> Bool {
    guard let o = v?.object, Set(o.keys) == ["circles", "people"] else { return false }
    return o.values.allSatisfy { $0.array?.allSatisfy { $0.string != nil } == true }
  }
}

extension CirclesModel {
  /// Today's automatic answers, opened with the audit key and merged (nil with none, or on a device without the key).
  public var autoSummary: AutoSummary? {
    guard let s = digest?["summary"], !s.isNull else { return nil }
    let seeds = device.auditSeeds()
    return seeds.isEmpty ? nil : AutoSummary.open(s, auditSeeds: seeds)
  }

  /// The label over the answers that came back to him instead of going automatically (desk-core's counted word).
  public func fellBackLabel(_ s: AutoSummary) -> String { word("summary.fell_back", n: s.fellBack.count) }

  /// What this device made of each question in the digest.
  private var openedQuestions: [DigestQuestion.Opened] {
    // without the audit key or a pinned genesis nothing can be checked here: the banner says which
    let seeds = device.auditSeeds()
    guard pinned, !seeds.isEmpty else { return [] }
    let comps = ledger.pinnedComponents
    return (digest?["questions"]?.array ?? []).map { DigestQuestion.open($0, components: comps, auditSeeds: seeds, answered: digestMemory.answered) }
  }

  /// The digest's questions this device checked and opened, of the kinds a server builds.
  public var digestQuestions: [DigestQuestion] {
    openedQuestions.compactMap { if case .question(let q) = $0 { q } else { nil } }
      // a calendar sorted already: a question from before, shown again by the relay
      .filter { q in q.calendar.map { ledger.calendarClass($0) == nil } != false }
  }

  /// How many of the digest's questions failed their check: said on screen, never dropped in silence.
  public var refusedQuestions: Int { openedQuestions.filter { $0 == .refused }.count }

  /// An answer's button, said from the change it signs, never by the label that came with it: a question could call
  /// "Not mine" "Mine".
  public func answerLabel(_ a: DigestQuestion.Answer) -> String {
    switch a.change["op"]?.string {
    case "calendar.classify": a.change["body"]?["class"]?.string.map(classWord) ?? ""
    case "calendar.seen": word("seenAll")
    case "quote.mark": word("revoke")
    default: ""
    }
  }

  /// A "Seen all" row as it is drawn: the event's title, or for a removed event (the day signer keeps no title) the word
  /// for an event, never the server's label; under it the label, the date and the time.
  public func seenRow(_ e: DigestQuestion.Entry) -> (title: String, detail: String) { Self.seenRow(e, removed: word("digest.removed_title")) }

  nonisolated public static func seenRow(_ e: DigestQuestion.Entry, removed: String) -> (title: String, detail: String) {
    let when = [e.date, e.time].filter { !$0.isEmpty }.joined(separator: ", ")
    return (e.kind == "removed" ? removed : e.title ?? removed, [e.label, when].filter { !$0.isEmpty }.joined(separator: " · "))
  }

  /// The digest question kinds the servers build (frontdesk/desk_digest.py: the day signer's calendar and seen, the
  /// export's lapsed). "trip" and "event" are in its KINDS, but nothing builds them yet.
  nonisolated public static let digestKinds: Set<String> = ["calendar", "seen", "lapsed"]

  /// Signs exactly the chosen answer's change ("Seen all", "Mine"), and remembers that this question is answered.
  public func answer(_ q: DigestQuestion, _ a: DigestQuestion.Answer) async {
    guard let chain = a.change["chain"]?.string, let op = a.change["op"]?.string, let obj = a.change["obj"]?.string, let body = a.change["body"] else { return }
    let l = Envelope.changeLeaf(chain: chain, op: op, obj: obj, baseVersion: ledger.version(chain, obj), body: body)
    // cancelled or refused, the question stays: only an answer that went, or waits to go, closes it
    let w = await signed(op: op, leaves: [l], path: "api/v1/circles/changes", target: "digest:\(q.id)", reason: answerLabel(a))
    if w.kept { remember { $0.answered[DigestMemory.key(q.from, q.id)] = q.seq } }
    await loadAsks()
  }

  // MARK: adding a device by its typed code (the Mac types; the phone shows the code)

  /// The new device: a one-time secret shown as the typed code, and its public keys posted to the relay under an HMAC
  /// with that secret (`POST /api/v1/approvers/pending`). → the code to show, nil when the server is away. One that was
  /// removed offers new keys: the chain takes a key once, for good.
  public func offerThisDevice() async -> String? {
    if pinned, let st = ledger.state, (try? newKeysIfRemoved(st)) == nil { return nil }
    guard let pub = try? device.ensure(), let agree = try? device.agreementPub() else { return nil }
    let secret = Bytes.random(16)
    let keys: Value = ["pub": .text(pub), "agree_pub": .text(agree)]
    guard let enc = try? DCBOR.encode(keys) else { return nil }
    let mac = Bytes.b64u(Data(HMAC<SHA256>.authenticationCode(for: Data("suslik-approver-v1".utf8) + enc, using: SymmetricKey(data: secret))))
    var body = keys.object ?? [:]
    body["mac"] = .text(mac)
    guard (try? await backend.sectionsData("POST", "api/v1/approvers/pending", query: [], body: Value.object(body).jsonData)) != nil else { return nil }
    pendingSecret = secret
    return try? TypedCode.encode(secret)
  }

  /// The enrolled device: the code typed or the QR scanned, the waiting keys (`{"pending": …}`) checked under it. → (pub, agree pub) to compare and add.
  public func takePending(code: String) async -> (pub: String, agree: String, secret: Data)? {
    guard let secret = Self.deviceSecret(code), let v = try? await get("api/v1/approvers/pending")["pending"], let pub = v["pub"]?.string,
      (try? Keys.publicKey(pub)) != nil, let agree = v["agree_pub"]?.string, DeviceKeys.sha(agree) != nil, let enc = try? DCBOR.encode(["pub": .text(pub), "agree_pub": .text(agree)])
    else { return nil }
    let mac = Bytes.b64u(Data(HMAC<SHA256>.authenticationCode(for: Data("suslik-approver-v1".utf8) + enc, using: SymmetricKey(data: secret))))
    guard v["mac"]?.string == mac else { return nil }
    return (pub, agree, secret)
  }

  /// The enrolled device, after `approver.add`: the pins (the genesis fingerprint) back to the new device, under the
  /// same secret, so the new device never takes them from the server alone. → whether the relay has them.
  public func sendPins(secret: Data) async -> Bool {
    guard pinned, let fp = device.pinnedFingerprint, let enc = try? DCBOR.encode(["fingerprint": .text(fp)]) else { return false }
    let mac = Bytes.b64u(Data(HMAC<SHA256>.authenticationCode(for: Data("suslik-pins-v1".utf8) + enc, using: SymmetricKey(data: secret))))
    let body: Value = ["pins": ["fingerprint": .text(fp)], "mac": .text(mac)]
    return (try? await backend.sectionsData("POST", "api/v1/approvers/pending/pins", query: [], body: body.jsonData)) != nil
  }

  /// The new device: the pins (`{"pins": null | {"pins", "mac"}}`), checked under its own secret, pinned; then the audit
  /// keys wrapped to it, checked against the chain, which only replays from that pin (loadLogs).
  public func takePins() async -> Bool {
    guard let secret = pendingSecret, let v = try? await get("api/v1/approvers/pending/pins")["pins"], let pins = v["pins"],
      let fp = pins["fingerprint"]?.string, DigestQuestion.isHash(fp), let enc = try? DCBOR.encode(pins)
    else { return false }
    let mac = Bytes.b64u(Data(HMAC<SHA256>.authenticationCode(for: Data("suslik-pins-v1".utf8) + enc, using: SymmetricKey(data: secret))))
    guard v["mac"]?.string == mac else { return false }
    device.pinnedFingerprint = fp
    pendingSecret = nil
    await loadLogs()
    await loadState()
    return true
  }
}
