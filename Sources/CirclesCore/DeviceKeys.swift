import Foundation

/// The devices' key-agreement keys and the wrapped audit keys (frontdesk/PROTOCOL.md §14, vectors/devices.json). Every
/// approving device has an X-Wing key beside its signing key; the approvers chain names it by hash. Whoever signs a
/// revocation, a new recovery code or the cancel of one draws a new audit key and wraps it for exactly the devices and recovery keys that
/// keep reading: what is sealed afterwards, a removed device cannot open.
public enum DeviceKeys {
  /// hex(sha256(the key's 1216 bytes)): how a record names a device's key-agreement key (`agree_sha256`), and how the
  /// wraps name a recovery key. nil for anything that is not an X-Wing public key.
  public static func sha(_ pub: String?) -> String? {
    guard let pub, let raw = try? Bytes.unb64u(pub), raw.count == 1216 else { return nil }
    return Bytes.hex(Bytes.sha256(raw))
  }

  /// The audit seeds, oldest first, sealed to a device's key (purpose "device") or a recovery key ("audit").
  public static func wrap(_ seeds: [Data], to pub: String, purpose: String) throws -> String {
    try Seal.seal(to: pub, purpose: purpose, DCBOR.encode(["audit_seeds": .array(seeds.map { .text(Bytes.hex($0)) })]))
  }

  /// The seeds a wrap holds, opened with this side's own seed.
  public static func open(_ wrap: String, seed: Data, purpose: String) throws -> [Data] {
    let v = try DCBOR.decode(try Seal.open(seed: seed, purpose: purpose, wrap))
    guard Set(v.object?.keys.map { $0 } ?? []) == ["audit_seeds"], let texts = v["audit_seeds"]?.array?.compactMap(\.string), !texts.isEmpty else {
      throw ProtoError("a wrap holds audit seeds")
    }
    let seeds = try texts.map { try Bytes.unhex($0) }
    guard seeds.allSatisfy({ $0.count == 32 }) else { throw ProtoError("an audit seed is 32 bytes") }
    return seeds
  }

  /// What is posted beside an approvers change, and the hash its record names it by.
  public struct Wraps: Sendable, Equatable {
    public var devices: [String: String]  // key id -> wrap
    public var recovery: [String: String]  // sha of the recovery key -> wrap
    public init(devices: [String: String] = [:], recovery: [String: String] = [:]) {
      self.devices = devices
      self.recovery = recovery
    }
    public init?(_ v: Value?) {
      guard let o = v?.object, Set(o.keys) == ["v", "devices", "recovery"], o["v"]?.int == 1, let d = o["devices"]?.object, let r = o["recovery"]?.object
      else { return nil }
      devices = d.compactMapValues(\.string)
      recovery = r.compactMapValues(\.string)
      guard devices.count == d.count, recovery.count == r.count else { return nil }
    }
    public var value: Value {
      ["v": 1, "devices": .object(devices.mapValues { .text($0) }), "recovery": .object(recovery.mapValues { .text($0) })]
    }
    public func sha256() throws -> String { Bytes.hex(Bytes.sha256(try DCBOR.encode(value))) }
  }

  /// One item of `GET /api/v1/approvers/audit-keys`' `generations`, checked against the verified record it names: the
  /// wraps are the very ones the record was signed over. nil when they are missing or others.
  public static func checked(_ item: Value, in st: Chains.State) -> (record: Chains.Record, wraps: Wraps)? {
    guard let seq = item["seq"]?.int, let rec = st.records["approvers"]?.first(where: { Int64($0.seq) == seq }), !rec.inBatch,
      let sha = rec.body["wraps_sha256"]?.string, let w = Wraps(item["wraps"]), (try? w.sha256()) == sha
    else { return nil }
    return (rec, w)
  }

  /// Whose entry of the wraps is read: a device's (its approver key id), or the recovery key's.
  public enum Reader: Sendable {
    case device(String)
    case recovery(pub: String)
  }

  /// The audit seeds of [reader] after reading [items] with its own key [seed], from the ones it [held]: its entry of
  /// each item in order, a record's new key only when it is the one the record names (`audit_pub`). What does not check
  /// is left out, and its record's seq named in `bad`.
  public static func read(_ items: [Value], as reader: Reader, seed: Data, held: [Data], state st: Chains.State) -> (seeds: [Data], bad: [Int64]) {
    var seeds = held, bad: [Int64] = []
    for item in items {
      guard let (rec, wraps) = checked(item, in: st) else { bad.append(item["seq"]?.int ?? -1); continue }
      let mine: String?, purpose: String
      switch reader {
      case .device(let key): (mine, purpose) = (wraps.devices[key], "device")
      case .recovery(let pub): (mine, purpose) = (sha(pub).flatMap { wraps.recovery[$0] }, "audit")
      }
      guard let mine else { continue }  // not for this reader
      guard let opened = try? open(mine, seed: seed, purpose: purpose),
        rec.body["audit_pub"]?.string.map({ pub in opened.contains { (try? Seal.publicKey(seed: $0)) == pub } }) ?? true
      else { bad.append(Int64(rec.seq)); continue }
      for s in opened where !seeds.contains(s) { seeds.append(s) }
    }
    return (seeds, bad)
  }

  /// Of [seeds], the ones whose key is an audit key of this chain, in the chain's order (oldest first): what a new
  /// device or a recovery key is given.
  public static func ofChain(_ seeds: [Data], _ st: Chains.State) -> [Data] {
    let by = Dictionary(seeds.compactMap { s in (try? Seal.publicKey(seed: s)).map { ($0, s) } }) { a, _ in a }
    return st.auditKeys.compactMap { by[$0.pub] }
  }

  /// An approvers change made with its wraps: the leaf's body, and what is posted beside the envelope.
  public struct Change: Sendable {
    public var body: Value
    public var wraps: Wraps
    /// The new audit key's seed, which its signer keeps whatever the wraps hold.
    public var newSeed: Data?
    /// Devices that keep the audit key but whose key-agreement key is missing: they read nothing new until they are
    /// added again.
    public var left: [String]
  }

  /// Makes the change [op] with [body] (without `audit_pub` and `wraps_sha256`) in the state [st], signed by [signer] at
  /// [now]: a new audit key where the op sets one, wrapped for exactly the devices and recovery keys the protocol names.
  /// [agree] gives a device's key-agreement key by its hash; one that is missing never stops a revocation, a rotation or
  /// a cancel: that device is left out. [held]: the signer's own seeds. [new]: the new key's seed when the caller drew
  /// it (a rotation's blob holds it too).
  public static func make(op: String, body: Value, in st: Chains.State, signer: String, now: Int64, held: [Data], new: Data? = nil,
                          agree: (String) -> String?) throws -> Change {
    let cancel = op == "recovery.cancel" && st.cancelsRevocation(body)
    let fresh: Data? = op == "approver.add" || cancel ? nil : new ?? Bytes.random(32)
    let all = ofChain(held, st) + [fresh].compactMap { $0 }
    // a device already in keeps its older seeds: only the new one goes to it
    let forDevices = fresh.map { [$0] } ?? all
    guard !all.isEmpty else { throw ProtoError("no audit key to pass on") }
    var w = Wraps(), left: [String] = []
    for key in st.wrapDevices(op: op, body: body, signer: signer, now: now).sorted() {
      let name = op == "approver.add" ? body["agree_sha256"]?.string : st.approvers[key]?.agreeSHA
      if let name, let pub = agree(name), DeviceKeys.sha(pub) == name {
        w.devices[key] = try wrap(forDevices, to: pub, purpose: "device")
      } else if op == "approver.add" || cancel {
        throw ProtoError("the device's key-agreement key is missing")
      } else {
        left.append(key)
      }
    }
    for pub in st.wrapRecovery(op: op, body: body, now: now) {
      guard let name = DeviceKeys.sha(pub) else { throw ProtoError("recovery_pub is not an X-Wing key") }
      w.recovery[name] = try wrap(all, to: pub, purpose: "audit")
    }
    var b = body
    if let fresh { b = b.setting("audit_pub", .text(try Seal.publicKey(seed: fresh))) }
    b = b.setting("wraps_sha256", .text(try w.sha256()))
    return Change(body: b, wraps: w, newSeed: fresh, left: left)
  }
}
