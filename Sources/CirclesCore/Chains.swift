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
    public var revokedAt: Int?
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
  }

  public struct Rotation: Sendable {
    public let seq: Int
    public let effectiveMs: Int64
    public let recoveryPub: String
    public let auditPub: String
    public let old: String
    public let newKey: String
    public let newPub: String
    public var cancelled = false
    public var settled = false
  }

  public struct State: Sendable {
    public let genesis: Value
    public let fingerprint: String
    public var approvers: [String: Approver] = [:]
    public var components: [String: String] = [:]
    public var recoveryPub: String
    public var auditPub: String
    public var rotations: [Rotation] = []
    public var records: [String: [Record]] = Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, []) })
    public var heads: [String: String] = [:]
    public var positions: [String: [String: Int]] = [:]
    public var versions: [String: Int] = [:]  // "chain\u{0}obj" -> version
    /// (key, ctr) -> C, across every chain: each counter names one envelope only.
    var counters: [String: [Int64: String]] = [:]

    public func seq(_ chain: String) -> Int { records[chain]?.count ?? 0 }

    /// Valid at an approvers position (default: the current head): added at or before it and not revoked by then.
    public func keyValid(_ key: String, at pos: Int? = nil) -> Bool {
      guard let a = approvers[key] else { return false }
      let p = pos ?? seq("approvers")
      return a.added <= p && (a.revokedAt.map { $0 > p } ?? true)
    }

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
    var st = State(genesis: g, fingerprint: gh, recoveryPub: g["recovery_pub"]!.string!, auditPub: g["audit_pub"]!.string!)
    for a in g["approvers"]!.array! {
      st.approvers[a["key"]!.string!] = Approver(key: a["key"]!.string!, pub: a["pub"]!.string!, kind: a["kind"]!.string!, added: 0)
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
        let key = env["key"]!.string!
        guard let signer = st.approvers[key], st.keyValid(key, at: ap) else {
          throw Failure("\(chain) #\(i) is not signed by a valid approver")
        }
        if let rev = signer.revokedAt, rev <= acknowledged(st, chain) {
          throw Failure("\(chain) #\(i) is signed by a key revoked before it")
        }
        let leaf = r["leaf"]!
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
        if chain == "approvers" { try applyApprover(&st, rec, published: published) }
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
    let signer = st.approvers[rec.signer]!
    switch rec.op {
    case "approver.add":
      guard let o = b.object, Set(o.keys).isSubset(of: ["key", "pub", "kind", "audit_wrap"]), o["kind"]?.string == "hardware",
        let pub = o["pub"]?.string, let key = o["key"]?.string, (try? Keys.keyID(pub)) == key, st.approvers[key] == nil
      else { throw Failure("approvers #\(i): a bad approver.add") }
      st.approvers[key] = Approver(key: key, pub: pub, kind: "hardware", added: i)
    case "approver.revoke":
      guard let key = b["key"]?.string, var target = st.approvers[key], target.revokedAt == nil else {
        throw Failure("approvers #\(i): revokes an unknown key")
      }
      guard target.kind != "recovery" else { throw Failure("approvers #\(i): the recovery approver is replaced only by recovery.rotate") }
      target.revokedAt = i
      st.approvers[key] = target
    case "component.add":
      guard let name = b["name"]?.string, ComponentSig.components.contains(name), let pub = b["pub"]?.string,
        (try? Keys.publicKey(pub)) != nil
      else { throw Failure("approvers #\(i): unknown component") }
      if let published, published(name) != pub { throw Failure("approvers #\(i): \(name)'s key is not the one it published") }
      st.components[name] = pub
    case "recovery.rotate":
      guard signer.kind == "recovery" else { throw Failure("approvers #\(i): a rotation is signed with the old recovery key") }
      guard let new = b["new"], let npub = new["pub"]?.string, let nkey = new["key"]?.string, (try? Keys.keyID(npub)) == nkey,
        st.approvers[nkey] == nil
      else { throw Failure("approvers #\(i): a bad new recovery key") }
      for k in ["recovery_pub", "audit_pub"] {
        guard let s = b[k]?.string, (try? Bytes.unb64u(s))?.count == 1216 else { throw Failure("approvers #\(i): \(k) is not an X-Wing key") }
      }
      st.rotations.append(Rotation(seq: i, effectiveMs: rec.ts + recoveryDelayMs, recoveryPub: b["recovery_pub"]!.string!,
                                   auditPub: b["audit_pub"]!.string!, old: signer.key, newKey: nkey, newPub: npub))
    case "recovery.cancel":
      guard let s = b["seq"]?.int, let k = st.rotations.firstIndex(where: { $0.seq == Int(s) }), signer.kind == "hardware" else {
        throw Failure("approvers #\(i): a bad cancel")
      }
      st.rotations[k].cancelled = true
    default:
      throw Failure("approvers #\(i): \(rec.op) does not belong in this chain")
    }
  }

  /// Rotations whose day has passed: the old recovery key is revoked and the new one takes its place.
  public static func settleRotations(_ st: inout State, now: Int64) {
    for k in st.rotations.indices {
      let r = st.rotations[k]
      guard !r.cancelled, r.effectiveMs <= now, !r.settled else { continue }
      if var old = st.approvers[r.old], old.revokedAt == nil {
        old.revokedAt = r.seq
        st.approvers[r.old] = old
      }
      st.approvers[r.newKey] = Approver(key: r.newKey, pub: r.newPub, kind: "recovery", added: r.seq)
      st.recoveryPub = r.recoveryPub
      st.auditPub = r.auditPub
      st.rotations[k].settled = true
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
