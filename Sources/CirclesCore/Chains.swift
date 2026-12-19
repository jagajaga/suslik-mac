import Foundation

/// The four signed chains and the genesis, replayed by the app for itself (a port of jagajaga/suslik
/// `frontdesk/chains.py`; PROTOCOL.md §4). Nothing desk-core or the gateway says is trusted: every record is checked
/// against approver keys that chain back to the genesis the app pinned at enrolment.
public enum Chains {
  public static let recoveryDelayMs: Int64 = 24 * 3600 * 1000
  static let recordKeys: Set<String> = ["v", "chain", "seq", "prev", "env", "leaf", "index", "path", "sig"]
  static let leafKeys: Set<String> = ["t", "salt", "chain", "op", "obj", "base_version", "body"]

  public struct Failure: Error, CustomStringConvertible, Equatable {
    public let description: String
    init(_ d: String) { description = d }
  }

  public struct Approver: Sendable, Equatable {
    public let key: String
    public let pub: String
    public let kind: String  // hardware | recovery
    public let added: Int  // approvers seq; 0 = the genesis
    public var revokedAt: Int?  // approvers seq of the revocation
    /// When it was enrolled: when its approver.add took effect (the genesis's ts).
    public var addedMs: Int64
    /// Added through recovery: until then it revokes no older approver and cancels nothing.
    public var provisionalUntil: Int64 = 0
    /// When it last revoked another approver.
    public var lastRevokeMs: Int64?
    /// Its key-agreement key, by hash (DeviceKeys.sha); the recovery approver has none.
    public var agreeSHA = ""
    /// The recovery key that added it, or that added the device that did while that one was provisional.
    public var via = ""
  }

  /// An audit key the chain set: the genesis's (seq 0), a revocation's from its record on, a rotation's once its day has
  /// passed.
  public struct AuditKey: Sendable, Equatable {
    public let seq: Int
    public let pub: String
    /// The seq of the rotation that brings it, for one that waits.
    public let rotation: Int?
  }

  public struct Record: Sendable {
    public let chain: String
    public let seq: Int
    public let hash: String
    public let prev: String
    public let env: Value
    public let leaf: Value
    public let index: Int
    public let path: [String]
    public let sig: String
    public var op: String { leaf["op"]?.string ?? "" }
    public var obj: String { leaf["obj"]?.string ?? "" }
    public var body: Value { leaf["body"] ?? .object([:]) }
    public var ts: Int64 { env["ts"]?.int ?? 0 }
    public var signer: String { env["key"]?.string ?? "" }
    /// Signed in a batch of decisions: it stays on the chain, and no reader applies it (PROTOCOL.md §2).
    var inBatch: Bool { env["op"]?.string == "asks.decide" }
  }

  public struct Rotation: Sendable {
    public let seq: Int
    public let effectiveMs: Int64
    public let recoveryPub: String
    public let auditPub: String
    public let old: String
    public let newKey: String
    public let newPub: String
    public var cancelledAt: Int?  // approvers seq of the cancel
    public var settled = false
    public var cancelled: Bool { cancelledAt != nil }
  }

  /// A recovery-key revocation of a seasoned device: it waits 72 hours, its target suspended meanwhile.
  public struct Revocation: Sendable {
    public let seq: Int
    public let target: String
    public let by: String
    public let effectiveMs: Int64
    public var cancelledAt: Int?
    public var settled = false
    /// A device removed the target at once meanwhile: nothing of it is left to cancel.
    public var overtaken = false
    public var cancelled: Bool { cancelledAt != nil }
  }

  public struct State: Sendable {
    public let genesis: Value
    public let fingerprint: String
    public var approvers: [String: Approver] = [:]
    public var components: [String: String] = [:]
    public var recoveryPub: String
    /// Every audit key the chain set, oldest first (auditPub(now:)).
    public var auditKeys: [AuditKey] = []
    public var rotations: [Rotation] = []
    public var revocations: [Revocation] = []
    /// The newest env.ts on the approvers chain: when each of its records takes effect.
    var approversTs: Int64?
    public var records: [String: [Record]] = Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, []) })
    public var heads: [String: String] = [:]
    public var positions: [String: [String: Int]] = [:]
    public var versions: [String: Int] = [:]  // "chain\u{0}obj" -> version
    /// (key, ctr) -> C, across every chain: each counter names one envelope only.
    var counters: [String: [Int64: String]] = [:]

    public func seq(_ chain: String) -> Int { records[chain]?.count ?? 0 }

    /// Valid at an approvers position (default: the current head): added at or before it, not revoked by then, and not
    /// suspended there, unless what it signs only narrows (Chains.narrows).
    public func keyValid(_ key: String, at pos: Int? = nil, narrowing: Bool = false) -> Bool {
      guard let a = approvers[key] else { return false }
      let p = pos ?? seq("approvers")
      return a.added <= p && (a.revokedAt.map { $0 > p } ?? true) && (narrowing || !suspended(key, at: p))
    }

    /// A recovery-key revocation of this key is pending at that approvers position (default: the current head), and not
    /// cancelled there.
    public func suspended(_ key: String, at pos: Int? = nil) -> Bool {
      let p = pos ?? seq("approvers")
      return revocations.contains { $0.target == key && $0.seq <= p && ($0.cancelledAt.map { $0 > p } ?? true) }
    }

    /// Whether this key was an approver here and is one no more at [ms]: removed for good, as the chain takes a key once.
    public func gone(_ key: String, by ms: Int64) -> Bool { approvers[key].map { $0.revokedAt != nil || removed(key, by: ms) } ?? false }

    /// A recovery-key revocation of this key, or a rotation away from it, not cancelled and due by [ms]: from then on it
    /// signs nothing on any chain, whatever approvers record comes after.
    func removed(_ key: String, by ms: Int64) -> Bool {
      rotations.contains { $0.old == key && !$0.cancelled && $0.effectiveMs <= ms }
        || revocations.contains { $0.target == key && !$0.cancelled && $0.effectiveMs <= ms }
    }

    /// When an approvers change signed at [ts] takes effect: the newest time the chain has seen, its own included. A
    /// record dated a little earlier never un-settles or re-orders anything.
    func approversAt(_ ts: Int64) -> Int64 { max(ts, approversTs ?? ts) }

    public var validKeys: [String: String] {
      approvers.filter { keyValid($0.key) }.mapValues(\.pub)
    }

    /// The version a new change of (chain, obj) must carry as its base_version.
    public func version(chain: String, obj: String) -> Int { versions["\(chain)\u{0}\(obj)"] ?? 0 }

    /// The newest recovery public key whose rotation has taken effect; never one still pending.
    public func effectiveRecoveryPub(now: Int64) -> String {
      var pub = recoveryPub
      for r in rotations where !r.cancelled && r.effectiveMs <= now { pub = r.recoveryPub }
      return pub
    }

    /// The audit key everything is sealed to at [now]: the one set by the newest approvers record that has taken effect.
    /// Newest by seq, so a rotation that takes effect after a later revocation brings back no key the removed device holds.
    public func auditPub(now: Int64) -> String {
      auditKeys.last { k in
        guard let seq = k.rotation else { return true }
        return rotations.contains { $0.seq == seq && !$0.cancelled && $0.effectiveMs <= now }
      }?.pub ?? ""
    }

    /// The recovery key in force, then a pending rotation's.
    public func recoveryPubs(now: Int64) -> [String] {
      [effectiveRecoveryPub(now: now)] + rotations.filter { !$0.cancelled && $0.effectiveMs > now }.map(\.recoveryPub)
    }

    /// The recovery keys an approvers change wraps the audit keys for, exactly (PROTOCOL.md §14), in the state before it:
    /// - a revocation: a pending rotation's, else the one in force. Once a rotation is pending the old code gets nothing
    ///   new, as it may be the leaked one;
    /// - a rotation: its own;
    /// - the cancel of a rotation: the one in force, which missed what was set while the rotation was pending.
    public func wrapRecovery(op: String, body: Value, now: Int64) -> [String] {
      let pubs = recoveryPubs(now: now)
      switch op {
      case "approver.revoke": return Array(pubs.suffix(from: pubs.count > 1 ? 1 : 0))
      case "recovery.rotate": return [body["recovery_pub"]?.string].compactMap { $0 }
      case "recovery.cancel": return cancelsRevocation(body) ? [] : Array(pubs.prefix(1))
      default: return []
      }
    }

    func cancelsRevocation(_ body: Value) -> Bool { revocations.contains { Int64($0.seq) == body["seq"]?.int } }

    /// The devices an approvers change carries a wrapped audit key for, exactly (PROTOCOL.md §14), in the state before it,
    /// settled at [now]: an addition's new device; the target of a cancelled revocation, which got nothing while it was
    /// suspended; else every device still an approver but the one revoked, and at a rotation none its signer (the old
    /// recovery key) added.
    public func wrapDevices(op: String, body: Value, signer: String, now: Int64) -> Set<String> {
      if op == "approver.add" { return Set([body["key"]?.string].compactMap { $0 }) }
      if op == "recovery.cancel", cancelsRevocation(body) { return Set(revocations.filter { Int64($0.seq) == body["seq"]?.int }.map(\.target)) }
      let left = approvers.values.filter { $0.kind == "hardware" && $0.revokedAt == nil && !suspended($0.key) && !removed($0.key, by: now) }
      return Set(left.filter { a in
        switch op {
        case "approver.revoke": a.key != body["key"]?.string
        case "recovery.rotate": a.via != signer
        default: true
        }
      }.map(\.key))
    }

    /// The highest counter this key has used, so a new envelope takes the next one.
    public func lastCounter(key: String) -> Int64 { counters[key]?.keys.max() ?? 0 }
  }

  /// Replays the chains from `genesis` (the bytes of anchor/genesis.cbor, whose hash the app pinned). `records` holds
  /// each chain's record files in order. `published` gives a component's own published key when the reader can see it
  /// (the app cannot: a `component.add` then stands on the owner's signature alone).
  /// [pinned] is the genesis fingerprint this device enrolled with: without one there is nothing to replay from, so
  /// there is no default (a genesis is never taken because a server sent it).
  public static func verify(genesis graw: Data, records files: [String: [Data]], pinned fingerprint: String,
                            published: ((String) -> String?)? = nil) throws -> State {
    let g: Value
    do { g = try DCBOR.decode(graw) } catch { throw Failure("the genesis is not well formed: \(error)") }
    do { try Genesis.check(g) } catch { throw Failure("\(error)") }
    let gh = try Genesis.fingerprint(graw)
    if fingerprint != gh { throw Failure("the genesis is not the one this device enrolled with") }
    var st = State(genesis: g, fingerprint: gh, recoveryPub: g["recovery_pub"]!.string!)
    st.auditKeys = [AuditKey(seq: 0, pub: g["audit_pub"]!.string!, rotation: nil)]
    for a in g["approvers"]!.array! {
      st.approvers[a["key"]!.string!] = Approver(key: a["key"]!.string!, pub: a["pub"]!.string!, kind: a["kind"]!.string!, added: 0,
                                                    addedMs: g["ts"]?.int ?? 0, agreeSHA: a["agree_sha256"]?.string ?? "")
    }
    st.components = g["components"]!.object!.compactMapValues(\.string)
    for chain in Envelope.chains {
      st.heads[chain] = gh
      st.positions[chain] = [gh: 0]
      for (n, raw) in (files[chain] ?? []).enumerated() {
        let i = n + 1
        let r = try parse(raw, chain: chain, seq: i)
        guard r["prev"]?.string == st.heads[chain] else { throw Failure("\(chain) #\(i) does not follow the record before it") }
        let env = r["env"]!
        do { try Envelope.check(env) } catch { throw Failure("\(chain) #\(i): \(error)") }
        let envHeads = env["heads"]!.object!.compactMapValues(\.string)
        guard let own = envHeads[chain], st.positions[chain]![own] != nil else {
          throw Failure("\(chain) #\(i) was signed against a head this chain never had")
        }
        guard let ap = st.positions["approvers"]![envHeads["approvers"]!] else {
          throw Failure("\(chain) #\(i) names an approvers head that is not in the chain")
        }
        var at = env["ts"]!.int!
        if chain == "approvers" {
          if let last = st.approversTs, at < last - approverBackMs {
            throw Failure("approvers #\(i) is signed more than 5 seconds before the newest approvers record")
          }
          at = st.approversAt(at)
          st.approversTs = at
          settle(&st, by: at, at: i)  // what had taken effect by the time this record was signed
        }
        let key = env["key"]!.string!, leaf = r["leaf"]!
        // valid where the signer stood, and not revoked anywhere this chain has already acknowledged; a suspended signer
        // only narrows
        let narrowing = narrows(chain: chain, op: leaf["op"]!.string!, body: leaf["body"]!)
        guard let signer = st.approvers[key], st.keyValid(key, at: ap, narrowing: narrowing) else {
          throw Failure("\(chain) #\(i) is not signed by a valid approver")
        }
        let acked = acknowledged(st, chain)
        if let rev = signer.revokedAt, rev <= acked { throw Failure("\(chain) #\(i) is signed by a key revoked before it") }
        if !narrowing, st.suspended(key, at: acked) { throw Failure("\(chain) #\(i) is signed by a key suspended before it") }
        // a waited revocation or a rotation is in effect at its due time, on every chain
        if st.removed(key, by: at) { throw Failure("\(chain) #\(i) is signed after its key was removed") }
        guard let index = r["index"]?.int, let path = r["path"]?.array?.compactMap(\.string), let sig = r["sig"]?.string,
          Envelope.verifyLeaf(env: env, leaf: leaf, index: Int(index), path: path, sig: sig, pub: signer.pub)
        else { throw Failure("\(chain) #\(i): the signature does not verify") }
        let c = Bytes.hex(try Envelope.commitment(env))
        let ctr = env["ctr"]!.int!
        if let seen = st.counters[key]?[ctr], seen != c { throw Failure("\(chain) #\(i) reuses a counter") }
        st.counters[key, default: [:]][ctr] = c
        let vk = "\(chain)\u{0}\(leaf["obj"]!.string!)"
        guard leaf["base_version"]!.int! == Int64(st.versions[vk] ?? 0) else { throw Failure("\(chain) #\(i) is stale (base_version)") }
        st.versions[vk] = (st.versions[vk] ?? 0) + 1
        let rec = Record(chain: chain, seq: i, hash: try recordHash(r), prev: r["prev"]!.string!, env: env,
                         leaf: leaf, index: Int(index), path: path, sig: sig)
        if chain == "approvers", !rec.inBatch { try applyApprover(&st, rec, published: published) }
        st.records[chain]!.append(rec)
        st.heads[chain] = rec.hash
        st.positions[chain]![rec.hash] = i
      }
    }
    return st
  }

  /// A record as everyone without its opening sees it, and what a head hashes (PROTOCOL.md §4): the envelope replaced
  /// by C, its salted commitment, beside the signer's key, the op and the approvers head the signature needs in clear.
  /// When the owner signed, and how often (ts, ctr, nonce, id), stay inside C.
  public static func committed(_ r: Value) throws -> Value {
    let env = r["env"] ?? .null
    guard let heads = env["heads"]?["approvers"], let key = env["key"], let op = env["op"] else { throw ProtoError("a record without its envelope") }
    return ["v": r["v"] ?? .null, "chain": r["chain"] ?? .null, "seq": r["seq"] ?? .null, "prev": r["prev"] ?? .null,
            "C": .text(Bytes.hex(try Envelope.commitment(env))), "key": key, "op": op, "heads_approvers": heads,
            "leaf": r["leaf"] ?? .null, "index": r["index"] ?? .null, "path": r["path"] ?? .null, "sig": r["sig"] ?? .null]
  }

  /// The head a record makes: hex(sha256(dCBOR(its committed form))).
  public static func recordHash(_ r: Value) throws -> String { Bytes.hex(Bytes.sha256(try DCBOR.encode(try committed(r)))) }

  static func parse(_ raw: Data, chain: String, seq: Int) throws -> Value {
    let r: Value
    do { r = try DCBOR.decode(raw) } catch { throw Failure("\(chain) #\(seq) is not well formed: \(error)") }
    guard let o = r.object, Set(o.keys) == recordKeys, o["v"]?.int == 1, o["chain"]?.string == chain,
      o["seq"]?.int == Int64(seq), o["prev"]?.string != nil
    else { throw Failure("\(chain) #\(seq) has the wrong fields or position") }
    guard let leaf = o["leaf"]?.object, leaf["t"]?.string == "change", leaf["chain"]?.string == chain else {
      throw Failure("\(chain) #\(seq) is not a change for this chain")
    }
    guard Set(leaf.keys) == leafKeys, leaf["op"]?.string != nil, leaf["obj"]?.string != nil, leaf["base_version"]?.int != nil,
      leaf["body"]?.object != nil
    else { throw Failure("\(chain) #\(seq): a change leaf is {t, salt, chain, op, obj, base_version, body}") }
    return r
  }

  /// The newest approvers position any earlier record of this chain was signed against.
  static func acknowledged(_ st: State, _ chain: String) -> Int {
    (st.records[chain] ?? []).map { st.positions["approvers"]![$0.env["heads"]!["approvers"]!.string!] ?? 0 }.max() ?? 0
  }

  static func applyApprover(_ st: inout State, _ rec: Record, published: ((String) -> String?)?) throws {
    let b = rec.body, i = rec.seq
    let signer = st.approvers[rec.signer]!, at = st.approversAt(rec.ts)  // when it takes effect
    let rule: Outcome
    do { rule = try ruledOps.contains(rec.op) ? approverRule(st, key: signer.key, op: rec.op, body: b, ts: rec.ts) : Outcome() }
    catch { throw Failure("approvers #\(i): \(error.description)") }
    switch rec.op {
    case "approver.add":
      guard let o = b.object, Set(o.keys) == ["key", "pub", "kind", "agree_sha256", "wraps_sha256"], o["kind"]?.string == "hardware",
        let pub = o["pub"]?.string, let key = o["key"]?.string, (try? Keys.keyID(pub)) == key, (try? Keys.publicKey(pub)) != nil, st.approvers[key] == nil,
        let agree = isSHA(o["agree_sha256"]), isSHA(o["wraps_sha256"]) != nil
      else { throw Failure("approvers #\(i): a bad approver.add") }
      guard !st.approvers.values.contains(where: { $0.agreeSHA == agree }) else {
        throw Failure("approvers #\(i): another device named that key-agreement key")
      }
      st.approvers[key] = Approver(key: key, pub: pub, kind: "hardware", added: i, addedMs: at, provisionalUntil: rule.provisionalUntil,
                                   agreeSHA: agree, via: signer.kind == "recovery" ? signer.key : rule.provisionalUntil > 0 ? signer.via : "")
    case "approver.revoke":
      guard Set(b.object?.keys.map { $0 } ?? []) == ["key", "audit_pub", "wraps_sha256"], isSHA(b["wraps_sha256"]) != nil else {
        throw Failure("approvers #\(i): a revocation is {key, audit_pub, wraps_sha256}")
      }
      try newAuditKey(&st, b["audit_pub"], at: i, rotation: nil)
      let key = b["key"]!.string!  // a live approver's: the rule
      st.approvers[signer.key]!.lastRevokeMs = at
      if rule.atOnce {
        st.approvers[key]!.revokedAt = i  // a device may retire itself
        for k in st.revocations.indices where st.revocations[k].target == key && !st.revocations[k].cancelled {
          (st.revocations[k].settled, st.revocations[k].overtaken) = (true, true)
        }
      } else {
        st.revocations.append(Revocation(seq: i, target: key, by: signer.key, effectiveMs: rule.effectiveMs!))
      }
    case "component.add":
      guard let name = b["name"]?.string, ComponentSig.components.contains(name), let pub = b["pub"]?.string,
        (try? Keys.publicKey(pub)) != nil
      else { throw Failure("approvers #\(i): unknown component") }
      if let published, published(name) != pub { throw Failure("approvers #\(i): \(name)'s key is not the one it published") }
      st.components[name] = pub
    case "recovery.rotate":
      guard Set(b.object?.keys.map { $0 } ?? []) == ["new", "recovery_pub", "audit_pub", "wraps_sha256", "blob_sha256"], isSHA(b["wraps_sha256"]) != nil,
        isSHA(b["blob_sha256"]) != nil
      else { throw Failure("approvers #\(i): a rotation is {new, recovery_pub, audit_pub, wraps_sha256, blob_sha256}") }
      guard let new = b["new"], Set(new.object?.keys.map { $0 } ?? []) == ["key", "pub"], let npub = new["pub"]?.string, let nkey = new["key"]?.string, (try? Keys.keyID(npub)) == nkey,
        st.approvers[nkey] == nil
      else { throw Failure("approvers #\(i): a bad new recovery key") }
      guard DeviceKeys.sha(b["recovery_pub"]?.string) != nil else { throw Failure("approvers #\(i): recovery_pub is not an X-Wing key") }
      try newAuditKey(&st, b["audit_pub"], at: i, rotation: i)
      st.rotations.append(Rotation(seq: i, effectiveMs: at + recoveryDelayMs, recoveryPub: b["recovery_pub"]!.string!,
                                   auditPub: b["audit_pub"]!.string!, old: signer.key, newKey: nkey, newPub: npub))
    case "recovery.cancel":
      // a cancelled revocation gives its target the audit keys it missed; a cancelled rotation sets a new audit key, so
      // the cancelled recovery key opens nothing sealed afterwards
      let want: Set<String> = rule.cancels == .rotation ? ["seq", "audit_pub", "wraps_sha256"] : ["seq", "wraps_sha256"]
      guard Set(b.object?.keys.map { $0 } ?? []) == want, isSHA(b["wraps_sha256"]) != nil else {
        throw Failure("approvers #\(i): this cancel is {\(want.sorted().joined(separator: ", "))}")
      }
      if rule.cancels == .rotation { try newAuditKey(&st, b["audit_pub"], at: i, rotation: nil) }
      let seq = b["seq"]!.int!  // a pending one's: the rule
      if rule.cancels == .rotation {
        for k in st.rotations.indices where Int64(st.rotations[k].seq) == seq { st.rotations[k].cancelledAt = i }
      } else {
        for k in st.revocations.indices where Int64(st.revocations[k].seq) == seq { st.revocations[k].cancelledAt = i }
      }
    default:
      throw Failure("approvers #\(i): \(rec.op) does not belong in this chain")
    }
  }

  /// A lowercase hex SHA-256.
  static func isSHA(_ v: Value?) -> String? {
    v?.string.flatMap { $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } ? $0 : nil }
  }

  /// A revocation, a rotation or the cancel of one sets a new audit key: an X-Wing key that was never one of this chain's, so none that a
  /// removed device holds comes back.
  static func newAuditKey(_ st: inout State, _ v: Value?, at i: Int, rotation: Int?) throws {
    guard let pub = v?.string, DeviceKeys.sha(pub) != nil, !st.auditKeys.contains(where: { $0.pub == pub }) else {
      throw Failure("approvers #\(i): audit_pub is not a new X-Wing key")
    }
    st.auditKeys.append(AuditKey(seq: i, pub: pub, rotation: rotation))
  }

  /// After the replay: rotations whose day, and recovery-key revocations whose 72 hours, have passed by [now] take effect,
  /// each from the record that began it. (On replay, what had passed by each approvers record's own time settled there.)
  public static func settleRotations(_ st: inout State, now: Int64) { settle(&st, by: now, at: nil) }

  /// The old recovery key and each target are revoked at approvers position [pos] (nil: at the record that began it), and
  /// the new recovery key takes its place.
  static func settle(_ st: inout State, by now: Int64, at pos: Int?) {
    for k in st.rotations.indices {
      let r = st.rotations[k]
      guard !r.cancelled, r.effectiveMs <= now, !r.settled else { continue }
      if let old = st.approvers[r.old], old.revokedAt == nil { st.approvers[r.old]!.revokedAt = pos ?? r.seq }
      st.approvers[r.newKey] = Approver(key: r.newKey, pub: r.newPub, kind: "recovery", added: r.seq, addedMs: r.effectiveMs)
      st.recoveryPub = r.recoveryPub
      st.rotations[k].settled = true
    }
    for k in st.revocations.indices {
      let r = st.revocations[k]
      guard !r.cancelled, r.effectiveMs <= now, !r.settled else { continue }
      if let t = st.approvers[r.target], t.revokedAt == nil { st.approvers[r.target]!.revokedAt = pos ?? r.seq }
      st.revocations[k].settled = true
    }
  }

  // MARK: the app's own marks (§8.2 "Signed marks", "After a restore")

  /// What the app last saw of each chain: `(seq, head)`. A chain now behind it, or rewritten below it, is a rollback,
  /// and the app raises the head-behind alarm (a push that goes through quiet hours).
  public struct Seen: Codable, Equatable, Sendable {
    public var seqs: [String: Int]
    public var heads: [String: String]
    public init(seqs: [String: Int] = [:], heads: [String: String] = [:]) {
      self.seqs = seqs
      self.heads = heads
    }
  }

  public enum MarkCheck: Equatable, Sendable {
    case ok
    case behind(chain: String)
    case rewritten(chain: String)
  }

  public static func check(_ st: State, against seen: Seen) -> MarkCheck {
    for chain in Envelope.chains {
      guard let seq = seen.seqs[chain], let head = seen.heads[chain] else { continue }
      if st.seq(chain) < seq { return .behind(chain: chain) }
      let here = seq == 0 ? st.fingerprint : st.records[chain]![seq - 1].hash
      if here != head { return .rewritten(chain: chain) }
    }
    return .ok
  }

  public static func seen(_ st: State) -> Seen {
    Seen(seqs: Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, st.seq($0)) }), heads: st.heads)
  }
}
