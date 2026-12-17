import CryptoKit
import Foundation

/// Suslik-to-Suslik pairing (docs/CIRCLES.md §10.4): a Suslik's fingerprint, the safety number two owners compare, the
/// safety QR, and the invite code a QR or link carries. All of it is worked out here, never taken from a server: the
/// server's `groups` are for tests only. federation/vectors/safety.json (jagajaga/suslik) pins the numbers byte for
/// byte, shared with Rust and Kotlin.
public enum Safety {
  /// The domain label hashed before both roots.
  static let label = Data("suslik-safety-v1".utf8)
  public static let iterations = 5_200
  /// The safety QR's version, and peer.verify's `version`.
  public static let version = 1

  /// A Suslik's id: lowercase hex of SHA-256 over its 32-byte Ed25519 root public key (as root.pin's obj).
  public static func fingerprint(root: Data) throws -> String {
    guard root.count == 32 else { throw ProtoError("a root is a 32-byte Ed25519 public key") }
    return Bytes.hex(Bytes.sha256(root))
  }

  /// Whether [s] is a fingerprint as the wire writes one: 64 lowercase hex characters.
  public static func isFingerprint(_ s: String) -> Bool {
    s.utf8.count == 64 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }

  /// The twelve groups of five digits: SHA-512 iterated 5,200 times over the label and both roots (sorted bytewise),
  /// the first 30 bytes as six 5-byte big-endian integers, each mod 10^10, each printed as two groups.
  public static func number(_ a: Data, _ b: Data) throws -> [String] {
    guard a.count == 32, b.count == 32 else { throw ProtoError("a root is a 32-byte Ed25519 public key") }
    let (lo, hi) = a.lexicographicallyPrecedes(b) || a == b ? (a, b) : (b, a)
    var d = label + lo + hi
    for _ in 0..<iterations { d = Data(SHA512.hash(data: d)) }
    let bytes = [UInt8](d.prefix(30))
    var groups: [String] = []
    for i in stride(from: 0, to: 30, by: 5) {
      let n = bytes[i..<i + 5].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 10_000_000_000
      let ten = String(n)
      let padded = String(repeating: "0", count: 10 - ten.count) + ten
      groups.append(String(padded.prefix(5)))
      groups.append(String(padded.suffix(5)))
    }
    return groups
  }

  /// What the safety QR holds: `suslik-safety:1:<fp lower>:<fp higher>`, the fingerprints sorted as strings, so both
  /// owners' QRs are the same text.
  public static func qrText(_ fpA: String, _ fpB: String) -> String {
    let (lo, hi) = fpA <= fpB ? (fpA, fpB) : (fpB, fpA)
    return "suslik-safety:\(version):\(lo):\(hi)"
  }

  /// Whether a scanned safety QR is this pair's: the same two fingerprints, in its version. Anything else (another
  /// pair, another version, not a safety QR) is no match.
  public static func matches(scanned: String, own: String, peer: String) -> Bool {
    let t = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
    let p = t.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    guard p.count == 4, p[0] == "suslik-safety", p[1] == String(version), isFingerprint(p[2]), isFingerprint(p[3]), own != peer else { return false }
    return t == qrText(own, peer)
  }

  /// Both sides of a pair, checked before anything is shown: each root hashes to its fingerprint, and our own is the
  /// one the chains pinned (`root.pin`). → the groups, or nil (shown as "can't be checked").
  public static func checked(selfRoot: Data, selfFP: String, peerRoot: Data, peerFP: String, pinned: String?) -> [String]? {
    guard let pinned, pinned == selfFP, selfFP != peerFP,
      (try? fingerprint(root: selfRoot)) == selfFP, (try? fingerprint(root: peerRoot)) == peerFP
    else { return nil }
    return try? number(selfRoot, peerRoot)
  }
}

/// The invite a Suslik's owner shows as a QR and a link (§10.4 step 1): base64url (no padding) of the dCBOR payload
/// `{v: 1, endpoint, group, token, fp, suite}`. The app reads it only to say whose Suslik it is and to refuse another
/// suite; the server checks it again.
public struct PeerInvite: Equatable, Sendable {
  /// The MLS ciphersuite this release speaks (MLS_256_XWING_CHACHA20POLY1305_SHA256_Ed25519, 0x004D).
  public static let suite: Int64 = 77

  public let code: String
  public let endpoint: String
  public let group: String
  public let fp: String
  public let suite: Int64

  public enum Problem: Error, Equatable {
    /// Not an invite (a mistyped or cut link).
    case malformed
    /// An invite of another suite: one of the two apps needs an update.
    case suite
  }

  /// Reads [code]. A payload that is not exactly the six fields, or not well-formed, is `.malformed`; a well-formed
  /// one of another suite is `.suite`.
  public static func read(_ code: String) -> Result<PeerInvite, Problem> {
    guard code.utf8.count <= 512, let raw = try? Bytes.unb64u(code), let p = try? DCBOR.decode(raw), let o = p.object, o.count == 6,
      o["v"] == .int(1), let endpoint = o["endpoint"]?.string, let url = URL(string: endpoint), url.scheme == "https", url.host() != nil,
      let group = o["group"]?.string, (try? Bytes.unb64u(group))?.count == 32,
      let token = o["token"]?.string, (try? Bytes.unb64u(token))?.count == 16,
      let fp = o["fp"]?.string, Safety.isFingerprint(fp), let suite = o["suite"]?.int
    else { return .failure(.malformed) }
    guard suite == Self.suite else { return .failure(.suite) }
    return .success(PeerInvite(code: code, endpoint: endpoint, group: group, fp: fp, suite: suite))
  }

  /// The host of the inviting Suslik's federation endpoint, for "Connect to the Suslik at …?".
  public var host: String { URL(string: endpoint)?.host() ?? endpoint }

  /// The code a link or QR text carries: `https://<server>/peer#<code>`, `suslik://peer#<code>` or the experimental
  /// app's scheme (`suslik-exp://peer#<code>`), each also as `?c=<code>`, or the bare code. nil for anything else.
  public static func code(in text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let c = URLComponents(string: t), let scheme = c.scheme?.lowercased() else {
      return t.isEmpty || t.contains(where: { $0.isWhitespace || $0 == "/" || $0 == ":" }) ? nil : t
    }
    // `#<code>` (the landing page's hand-over), or `?c=<code>` (the form some launchers keep when they drop fragments)
    let query = c.queryItems?.first { $0.name == "c" }?.value
    guard let found = c.fragment.flatMap({ $0.isEmpty ? nil : $0 }) ?? query.flatMap({ $0.isEmpty ? nil : $0 }) else { return nil }
    switch scheme {
    case "suslik", "suslik-exp":
      guard c.host?.lowercased() == "peer", c.path.isEmpty || c.path == "/" else { return nil }
    case "https":
      guard c.path == "/peer", c.host?.isEmpty == false else { return nil }
    default:
      return nil
    }
    return found
  }

  /// The link the QR encodes: the landing page on this owner's own server, which hands over to the app.
  /// nil for a server that is not an https address (the demo's).
  public static func landing(server: String, code: String) -> URL? {
    var s = server
    while s.hasSuffix("/") { s.removeLast() }
    guard let u = URL(string: "\(s)/peer#\(code)"), u.scheme == "https", u.host() != nil else { return nil }
    return u
  }
}

/// The pre-signed revocation (docs/CIRCLES.md §10.7): fed-signer's "revoked, no successor" statement about this
/// owner's own root, which the app keeps so that, if his server is compromised, it can tell every connected Suslik
/// without that server. The server seals it to this device's P-256 key-agreement key (the audit wrap's key): HPKE base
/// mode, DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM, info "suslik-revocation-wrap-v1", empty aad, laid out
/// as enc (65 bytes, SEC1) ‖ ct. federation/vectors/revocation-wrap.json pins it, shared with Rust and Kotlin.
public enum Revocation {
  public static let info = Data("suslik-revocation-wrap-v1".utf8)
  static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

  /// peer.revocation's obj: "revocation:" and the first 32 hex digits of SHA-256 over the agree_pub bytes.
  public static func obj(agreePub: String) throws -> String {
    let raw = try Bytes.unb64u(agreePub)
    guard raw.count == 65, raw.first == 0x04 else { throw ProtoError("agree_pub is an uncompressed P-256 point") }
    return "revocation:" + Bytes.hex(Bytes.sha256(raw)).prefix(32)
  }

  /// Opens `wrapped` (base64url) with this device's key-agreement key: the notice, as the server sealed it.
  public static func open<K: HPKEDiffieHellmanPrivateKey>(_ wrapped: String, key: K) throws -> Data {
    let raw = try Bytes.unb64u(wrapped)
    guard raw.count > 65 else { throw ProtoError("a bad revocation wrap") }
    var r = try HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info, encapsulatedKey: raw.prefix(65))
    return try r.open(raw.dropFirst(65))
  }

  /// Whether [notice] is a revocation of the root [fp]: {kind: "revoked", signed: {v, kind: "revoked", root, fp, ts},
  /// sig}. It is kept and posted unchanged; this only refuses to keep something else.
  public static func isNotice(_ notice: Data, fp: String?) -> Bool {
    guard let v = try? Value.parse(json: notice), v["kind"]?.string == "revoked", let s = v["signed"], s["kind"]?.string == "revoked",
      let nfp = s["fp"]?.string, Safety.isFingerprint(nfp), s["root"]?.string != nil, v["sig"]?.string != nil
    else { return false }
    return fp == nil || fp == nfp
  }

  /// Where a peer takes the notice: `<endpoint>/notice` (its endpoint ends in /federation/v1), https only.
  public static func noticeURL(endpoint: String) -> URL? {
    var e = endpoint
    while e.hasSuffix("/") { e.removeLast() }
    guard let u = URL(string: e + "/notice"), u.scheme == "https", u.host() != nil else { return nil }
    return u
  }
}
