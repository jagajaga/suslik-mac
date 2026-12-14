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
  public let answers: [Answer]

  /// Checks the signature against the genesis key of [from], the sealed bytes against `sealed_sha256`, a sequence
  /// above the last one this device took from that signer, and opens the seal with the audit key.
  public static func open(_ q: Value, components: [String: String], auditSeed: Data, lastSeq: Int64) -> DigestQuestion? {
    guard let from = q["from"]?.string, ["day-signer", "desk-export"].contains(from), let item = q["item"], item["by"]?.string == from,
      let o = ComponentSig.verify(signed: item, kind: "digest", components: components.filter { $0.key == from }), o["k"]?.string == "digest",
      let sealed = q["sealed"]?.string, let raw = try? Bytes.unb64u(sealed), Bytes.hex(Bytes.sha256(raw)) == o["sealed_sha256"]?.string,
      let seq = o["seq"]?.int, seq > lastSeq,
      let plain = try? Seal.open(seed: auditSeed, purpose: "digest", sealed), let p = try? DCBOR.decode(plain), p["v"]?.int == 1,
      let text = p["text"]?.string
    else { return nil }
    let answers = (p["answers"]?.array ?? []).compactMap { a -> Answer? in
      guard let id = a["id"]?.string, let label = a["label"]?.string, let c = a["change"], let chain = c["chain"]?.string,
        ["changes", "release"].contains(chain), c["op"]?.string != nil, c["obj"]?.string != nil, c["body"]?.object != nil
      else { return nil }
      return Answer(id: id, label: label, change: c)
    }
    return DigestQuestion(id: o["id"]?.string ?? "", kind: o["kind"]?.string ?? p["kind"]?.string ?? "", from: from, seq: seq, text: text,
                          detail: p["detail"]?.string, answers: answers)
  }
}

extension CirclesModel {
  /// Today's automatic answers, opened with the audit key and merged (nil with none, or on a device without the key).
  public var autoSummary: AutoSummary? {
    guard let s = digest?["summary"], !s.isNull, let seed = device.auditSeed() else { return nil }
    return AutoSummary.open(s, auditSeed: seed)
  }

  /// The label over the answers that came back to him instead of going automatically (desk-core's counted word).
  public func fellBackLabel(_ s: AutoSummary) -> String { word("summary.fell_back", n: s.fellBack.count) }

  /// The digest's questions this device could check and open (one it cannot is left out, never shown unchecked), of
  /// the kinds a server builds: a trip, a new event or a kind this app does not know shows nothing, no card and no
  /// answer to tap.
  public var digestQuestions: [DigestQuestion] {
    guard let seed = device.auditSeed() else { return [] }
    let comps = ledger.pinnedComponents
    return (digest?["questions"]?.array ?? []).compactMap { q in
      DigestQuestion.open(q, components: comps, auditSeed: seed, lastSeq: digestSeqs[q["from"]?.string ?? ""] ?? -1)
    }.filter { Self.digestKinds.contains($0.kind) }
  }

  /// The digest question kinds the servers build (frontdesk/desk_digest.py: the day signer's calendar and seen, the
  /// export's lapsed). "trip" and "event" are in its KINDS, but nothing builds them yet.
  nonisolated public static let digestKinds: Set<String> = ["calendar", "seen", "lapsed"]

  /// Signs exactly the chosen answer's change ("Seen all", "Mine", "Yes, a trip"), and moves the signer's sequence on.
  public func answer(_ q: DigestQuestion, _ a: DigestQuestion.Answer) async {
    guard let chain = a.change["chain"]?.string, let op = a.change["op"]?.string, let obj = a.change["obj"]?.string, let body = a.change["body"] else { return }
    let l = Envelope.changeLeaf(chain: chain, op: op, obj: obj, baseVersion: ledger.version(chain, obj), body: body)
    await signedWrite(op: op, leaves: [l], path: "api/v1/circles/changes", target: "digest:\(q.id)", reason: a.label)
    digestSeqs[q.from] = max(digestSeqs[q.from] ?? -1, q.seq)
    await loadAsks()
  }

  // MARK: adding a device by its typed code (the Mac types; the phone shows the code)

  /// The new device: a one-time secret shown as the typed code, and its public keys posted to the relay under an HMAC
  /// with that secret (`POST /api/v1/approvers/pending`). → the code to show, nil when the server is away.
  public func offerThisDevice() async -> String? {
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

  /// The enrolled device: the code typed, the waiting keys checked under it. → (pub, agree pub) to compare and add.
  public func takePending(code: String) async -> (pub: String, agree: String, secret: Data)? {
    guard let secret = try? TypedCode.decode(code), let v = try? await get("api/v1/approvers/pending"), let pub = v["pub"]?.string,
      let agree = v["agree_pub"]?.string, let enc = try? DCBOR.encode(["pub": .text(pub), "agree_pub": .text(agree)])
    else { return nil }
    let mac = Bytes.b64u(Data(HMAC<SHA256>.authenticationCode(for: Data("suslik-approver-v1".utf8) + enc, using: SymmetricKey(data: secret))))
    guard v["mac"]?.string == mac else { return nil }
    return (pub, agree, secret)
  }

  /// The enrolled device, after `approver.add`: the pins (the genesis fingerprint) back to the new device, under the
  /// same secret, so the new device never takes them from the server alone.
  public func sendPins(secret: Data) async {
    guard let fp = ledger.state?.fingerprint, let enc = try? DCBOR.encode(["fingerprint": .text(fp)]) else { return }
    let mac = Bytes.b64u(Data(HMAC<SHA256>.authenticationCode(for: Data("suslik-pins-v1".utf8) + enc, using: SymmetricKey(data: secret))))
    let body: Value = ["pins": ["fingerprint": .text(fp)], "mac": .text(mac)]
    _ = try? await backend.sectionsData("POST", "api/v1/approvers/pending/pins", query: [], body: body.jsonData)
  }

  /// The new device: the pins, checked under its own secret, pinned; then its audit wrap taken from the chain.
  public func takePins() async -> Bool {
    guard let secret = pendingSecret, let v = try? await get("api/v1/approvers/pending/pins"), let fp = v["pins"]?["fingerprint"]?.string,
      let enc = try? DCBOR.encode(["fingerprint": .text(fp)])
    else { return false }
    let mac = Bytes.b64u(Data(HMAC<SHA256>.authenticationCode(for: Data("suslik-pins-v1".utf8) + enc, using: SymmetricKey(data: secret))))
    guard v["mac"]?.string == mac else { return false }
    device.pinnedFingerprint = fp
    pendingSecret = nil
    await loadLogs()
    if let key = device.keyID, let wrap = ledger.records("approvers", op: "approver.add").last(where: { $0.body["key"]?.string == key })?.body["audit_wrap"]?.string {
      try? device.takeAuditWrap(wrap)
    }
    await loadState()
    return true
  }
}
