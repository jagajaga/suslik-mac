import Foundation

/// Owner signatures (frontdesk/PROTOCOL.md §3): an envelope signs a Merkle root over typed, salted leaves; one
/// biometric covers one envelope, and each recipient gets only its own leaf and the path to the root.
///
///     C   = H(dCBOR(env with heads.approvers removed))
///     msg = label ‖ C ‖ bytes(heads.approvers) ‖ root
public enum Envelope {
  public static let chains = ["approvers", "askers", "release", "changes"]
  public static let depth = 8
  public static let labelDecide = Data("suslik-decide-v1".utf8)
  public static let labelChange = Data("suslik-change-v1".utf8)
  public static let leafTypes: Set<String> = ["change", "decision.page", "decision.sender", "text"]
  static let envKeys: Set<String> = ["salt", "id", "op", "ts", "nonce", "key", "ctr", "heads"]

  public static func check(_ env: Value) throws {
    guard let o = env.object, Set(o.keys) == envKeys else {
      throw ProtoError("an envelope has exactly salt, id, op, ts, nonce, key, ctr, heads")
    }
    guard let salt = o["salt"]?.string, try Bytes.unb64u(salt).count == 16,
      let nonce = o["nonce"]?.string, try Bytes.unb64u(nonce).count >= 16
    else { throw ProtoError("salt is 128 bits, nonce at least 128") }
    guard let op = o["op"]?.string, !op.isEmpty, let id = o["id"]?.string, !id.isEmpty else {
      throw ProtoError("op and id are text")
    }
    for k in ["ts", "ctr"] {
      guard let n = o[k]?.int, n >= 0 else { throw ProtoError("\(k) is a non-negative integer") }
    }
    guard let key = o["key"]?.string, key.utf8.count == 32 else { throw ProtoError("key is a key id") }
    guard let heads = o["heads"]?.object, Set(heads.keys) == Set(chains) else {
      throw ProtoError("heads names the four chains")
    }
    for c in chains {
      guard let h = heads[c]?.string else { throw ProtoError("a head is a hash") }
      _ = try Bytes.unhex32(h)
    }
  }

  /// C: the envelope with heads.approvers left out (it is signed in clear).
  public static func commitment(_ env: Value) throws -> Data {
    try check(env)
    var heads = env["heads"]!.object!
    heads["approvers"] = nil
    return Bytes.sha256(try DCBOR.encode(env.setting("heads", .object(heads))))
  }

  public static func label(op: String) -> Data { decideOps.contains(op) ? labelDecide : labelChange }
  /// The decision ops, both signed under "suslik-decide-v1": a batch of template decisions, and one card's decision.
  public static let decideOps: Set<String> = ["asks.decide", "asks.decide1"]

  public static func signedMessage(label: Data, c: Data, headsApprovers: String, root: Data) throws -> Data {
    guard c.count == 32, root.count == 32 else { throw ProtoError("C and the root are 32 bytes") }
    return label + c + (try Bytes.unhex32(headsApprovers)) + root
  }

  public static func message(env: Value, root: Data) throws -> Data {
    try signedMessage(label: label(op: env["op"]!.string!), c: commitment(env),
                      headsApprovers: env["heads"]!["approvers"]!.string!, root: root)
  }

  // MARK: leaves and the tree

  public static func leafHash(_ leaf: Value) throws -> Data {
    guard let t = leaf["t"]?.string, leafTypes.contains(t), let salt = leaf["salt"]?.string else {
      throw ProtoError("not a typed, salted leaf")
    }
    guard try Bytes.unb64u(salt).count == 16 else { throw ProtoError("a leaf's salt is 128 bits") }
    return Bytes.sha256(Data([0]) + (try DCBOR.encode(leaf)))
  }

  static func inner(_ a: Data, _ b: Data) -> Data { Bytes.sha256(Data([1]) + a + b) }

  /// The root over `leafHashes`, padded to 2^8 with `pad` (fresh random 32-byte values unless a test fixes them), and
  /// each real leaf's path: the sibling hashes, bottom up, hex.
  public static func merkle(_ leafHashes: [Data], pad: ((Int) -> [Data])? = nil) throws -> (root: Data, paths: [[String]]) {
    let n = leafHashes.count, width = 1 << depth
    guard (1...width).contains(n) else { throw ProtoError("a batch holds 1 to 256 leaves") }
    var level = leafHashes + (pad?(width - n) ?? (0..<(width - n)).map { _ in Bytes.random(32) })
    var paths = Array(repeating: [String](), count: n)
    var idx = Array(0..<n)
    while level.count > 1 {
      for j in 0..<n {
        paths[j].append(Bytes.hex(level[idx[j] ^ 1]))
        idx[j] >>= 1
      }
      level = stride(from: 0, to: level.count, by: 2).map { inner(level[$0], level[$0 + 1]) }
    }
    return (level[0], paths)
  }

  public static func root(leafHash: Data, index: Int, path: [String]) throws -> Data {
    guard (0..<(1 << depth)).contains(index), path.count == depth else { throw ProtoError("a path has exactly 8 hashes") }
    var h = leafHash, i = index
    for sib in path {
      let s = try Bytes.unhex32(sib)
      h = i & 1 == 1 ? inner(s, h) : inner(h, s)
      i >>= 1
    }
    return h
  }

  // MARK: signing and verifying

  /// The signed wire form `{env, leaves: [{leaf, index, path}], sig}` (one envelope, one biometric).
  public struct Signed: Sendable, Equatable {
    public var env: Value
    public var leaves: [(leaf: Value, index: Int, path: [String])]
    public var sig: String

    public static func == (a: Signed, b: Signed) -> Bool { a.wire == b.wire }

    public var wire: Value {
      .object([
        "env": env, "sig": .text(sig),
        "leaves": .array(leaves.map { .object(["leaf": $0.leaf, "index": .int(Int64($0.index)), "path": .array($0.path.map { .text($0) })]) }),
      ])
    }

    public init(env: Value, leaves: [(leaf: Value, index: Int, path: [String])], sig: String) {
      self.env = env
      self.leaves = leaves
      self.sig = sig
    }

    public init(wire: Value) throws {
      guard let env = wire["env"], let sig = wire["sig"]?.string, let ls = wire["leaves"]?.array else {
        throw ProtoError("a signed envelope is {env, leaves, sig}")
      }
      self.env = env
      self.sig = sig
      leaves = try ls.map {
        guard let leaf = $0["leaf"], let i = $0["index"]?.int, let p = $0["path"]?.array?.compactMap(\.string) else {
          throw ProtoError("a leaf is {leaf, index, path}")
        }
        return (leaf, Int(i), p)
      }
    }
  }

  /// Signs `leaves` under `env` with `signer`: the message is built here, the signer only signs bytes.
  public static func sign(env: Value, leaves: [Value], signer: ApproverSigner, pad: ((Int) -> [Data])? = nil) async throws -> Signed {
    let (root, paths) = try merkle(leaves.map(leafHash), pad: pad)
    let sig = try await signer.sign(try message(env: env, root: root))
    return Signed(env: env, leaves: leaves.enumerated().map { ($1, $0, paths[$0]) }, sig: sig)
  }

  public static func verifyLeaf(env: Value, leaf: Value, index: Int, path: [String], sig: String, pub: String) -> Bool {
    guard let r = try? root(leafHash: leafHash(leaf), index: index, path: path), let m = try? message(env: env, root: r) else {
      return false
    }
    return Keys.verify(pub: pub, message: m, signature: sig)
  }

  /// The asker page's check: it has C, never the envelope.
  public static func verifyPageLeaf(c: String, headsApprovers: String, op: String, leaf: Value, index: Int, path: [String],
                                    sig: String, pub: String) -> Bool {
    guard let r = try? root(leafHash: leafHash(leaf), index: index, path: path), let cb = try? Bytes.unhex32(c),
      let m = try? signedMessage(label: label(op: op), c: cb, headsApprovers: headsApprovers, root: r)
    else { return false }
    return Keys.verify(pub: pub, message: m, signature: sig)
  }

  /// A fresh envelope for `op`, signed against the heads the app last verified.
  public static func make(op: String, key: String, ctr: Int64, heads: [String: String], ts: Int64? = nil) -> Value {
    .object([
      "salt": .text(Bytes.salt()), "id": .text(Bytes.hex(Bytes.random(10))), "op": .text(op),
      "ts": .int(ts ?? Int64(Date().timeIntervalSince1970 * 1000)), "nonce": .text(Bytes.salt()), "key": .text(key),
      "ctr": .int(ctr), "heads": .object(heads.mapValues { .text($0) }),
    ])
  }

  /// A `change` leaf: it becomes a record of `chain`; `baseVersion` is the number of earlier records with the same
  /// (chain, obj).
  public static func changeLeaf(chain: String, op: String, obj: String, baseVersion: Int, body: Value) -> Value {
    .object([
      "t": "change", "salt": .text(Bytes.salt()), "chain": .text(chain), "op": .text(op), "obj": .text(obj),
      "base_version": .int(Int64(baseVersion)), "body": body,
    ])
  }
}
