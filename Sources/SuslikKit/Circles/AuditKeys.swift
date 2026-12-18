import CirclesCore
import Foundation

/// The audit keys on this device (frontdesk/PROTOCOL.md §14): what is sealed to the owner opens with one of the seeds
/// held here, and every approvers change passes the right seeds on, wrapped for the devices that keep reading.
extension CirclesModel {
  /// The devices' key-agreement keys this device verified once, by the hash the signed chain names them with. The
  /// server may lose a key or leave one out; a revocation is then wrapped from this copy.
  func rememberAgree(_ pubs: [String]) {
    let named = Set(ledger.state?.approvers.values.map(\.agreeSHA) ?? [])
    let new = pubs.compactMap { p in DeviceKeys.sha(p).map { ($0, p) } }.filter { named.contains($0.0) && agreePubs[$0.0] == nil }
    guard !new.isEmpty else { return }
    for (sha, pub) in new { agreePubs[sha] = pub }
    if let files { Self.saveAgree(agreePubs, to: files.appendingPathComponent(Self.agreeFile)) }
  }

  nonisolated static let agreeFile = "circles-agree.json"

  /// The kept copies, each checked against its hash again: the file itself proves nothing.
  nonisolated static func loadAgree(from url: URL) -> [String: String] {
    let kept = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    return kept.filter { DeviceKeys.sha($0.value) == $0.key }
  }

  nonisolated static func saveAgree(_ pubs: [String: String], to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let d = try? JSONEncoder().encode(pubs) { try? d.write(to: url, options: [.atomic, .completeFileProtection]) }
  }

  /// A device's key-agreement key by its hash: the copy kept here, or this device's own.
  func agreePub(_ sha: String) -> String? {
    if let p = agreePubs[sha] ?? adding[sha] { return p }
    return (try? device.agreementPub()).flatMap { DeviceKeys.sha($0) == sha ? $0 : nil }
  }

  /// Reads the wrapped audit keys and the devices' keys when the approvers chain has grown since the last read, so that
  /// what is sealed to a new audit key opens here. [again]: read now whatever was read before.
  func readAuditKeys(again: Bool = false) async {
    guard pinned, let seq = ledger.state?.seq("approvers"), again || auditKeysAt != seq,
      let v = try? await get("api/v1/approvers/audit-keys"), let st = ledger.state
    else { return }
    rememberAgree(v["agree_pubs"]?.object?.values.compactMap(\.string) ?? [])
    if let key = device.keyID, let seed = try? device.agreeSeed() {
      let items = v["generations"]?.array ?? []
      let (seeds, bad) = DeviceKeys.read(items, as: .device(key), seed: seed, held: device.auditSeeds(), state: st)
      try? device.keepAudit(seeds)
      // a file the server lost is not a wrap that fails: what matters then is whether this device has the key in force
      wrapsBad = items.contains { !($0["wraps"]?.isNull ?? true) && bad.contains($0["seq"]?.int ?? -1) }
    }
    let held = Set(device.auditSeeds().compactMap { try? Seal.publicKey(seed: $0) })
    auditKeyMissing = !held.contains(st.auditPub(now: now()))
    auditKeysAt = seq
    recheck()
  }

  /// This device cannot open what is sealed from now on, or a wrap for it did not check: the line to show, nil when all
  /// is well.
  public var auditKeyLine: String? { pinned && keyValid && (auditKeyMissing || wrapsBad) ? word("audit_key.missing") : nil }

  // MARK: making a change

  /// The approvers change [op] as it is signed now, and what goes beside it: the new audit key's seed is kept here
  /// before anything is sent, since the change may land by the direct path alone.
  func keyChange(_ op: String, obj: String, body: Value, signer key: String? = nil, held: [Data]? = nil, new: Data? = nil, beside: [Value] = []) throws -> KeyChange {
    guard let st = ledger.state, let me = key ?? device.keyID else { throw ApproverDevice.Failure.notPinned }
    let c = try DeviceKeys.make(op: op, body: body, in: st, signer: me, now: now(), held: held ?? device.auditSeeds(), new: new, agree: agreePub)
    if let s = c.newSeed { try device.keepAudit([s]) }
    return KeyChange(leaves: [leaf("approvers", op, obj, c.body)] + beside, extra: ["wraps": c.wraps.value], left: c.left, newSeed: c.newSeed)
  }

  /// The audit seeds the recovery code gives: the blob's own, then those wrapped to its recovery key since.
  func recoverySeeds(_ contents: Recovery.Contents, _ derived: Recovery.Derived, in st: Chains.State) async -> [Data] {
    let blob = contents.auditSeeds.compactMap { try? Bytes.unhex($0) }
    guard let v = try? await get("api/v1/approvers/audit-keys") else { return blob }
    return DeviceKeys.read(v["generations"]?.array ?? [], as: .recovery(pub: derived.recoveryPub), seed: derived.recoverySeed, held: blob, state: st).seeds
  }

  /// What a change made again has to remember: the devices it had to leave out when last made, and those he was told of.
  private final class Making { var left: [String] = [], told: Set<String> = [] }

  /// The devices [op] hands an audit key that he has not seen ([seen]: those on the page he acted on), so that each is
  /// named before he confirms: it stays, and reads what comes next. One he is adding now he has named himself.
  func cameIn(_ op: String, body: Value, signer key: String? = nil, seen: Set<String>) -> Set<String> {
    guard op != "approver.add", let st = ledger.state, let me = key ?? device.keyID else { return [] }
    return st.wrapDevices(op: op, body: body, signer: me, now: now()).subtracting(seen)
  }

  /// That the devices [keys] came in meanwhile, and will read what comes next.
  public func cameLine(_ keys: Set<String>) -> String {
    let names = keys.sorted().map { ledger.approverName($0) ?? local("card.unverified_name") }.joined(separator: ", ")
    return ServerLine.filled(word("device.came"), ["device": names]) ?? names
  }

  struct KeyChange {
    var leaves: [Value]
    var extra: [String: Value]
    var left: [String]
    var newSeed: Data?
  }

  /// Signs and sends one approvers change. The server refuses wraps made for other devices than the chain now holds
  /// (`bad_wraps`) and a change signed at older heads (`heads`): then the chain and the keys are read again, and the
  /// change is made and signed again, once, under the same confirmation. A device that is not among those he has [seen]
  /// is named in what he confirms; one that came in only now takes a new confirmation, which names it.
  @discardableResult
  func signedKeyChange(_ op: String, obj: String, body: Value, method: String = "POST", path: String, extra: [String: Value] = [:], beside: [Value] = [],
                       kind: SignedWrite.Kind = .change, target: String, reason: String, narrowing: Bool = false, seen: Set<String>? = nil) async -> Value? {
    let making = Making(), seen = seen ?? Set(approverKeys)
    let make: Remake = { [self] in
      guard let c = try? keyChange(op, obj: obj, body: body, beside: beside) else { return nil }
      let came = cameIn(op, body: body, seen: seen), news = !came.isSubset(of: making.told)
      making.left = c.left
      making.told.formUnion(came)
      return (c.leaves, extra.merging(c.extra) { a, _ in a }, news ? "\(reason). \(cameLine(came))" : nil)
    }
    guard let first = make() else { notice = Notice(text: needsServer, bad: true); return nil }
    let v = await signedWrite(op: op, leaves: first.leaves, method: method, path: path, extra: first.extra, kind: kind, target: target, reason: first.confirm ?? reason,
                              queueOffline: false, narrowing: narrowing, remake: make)
    if v != nil, let line = leftLine(making.left) { notice = Notice(text: line, bad: true) }
    return v
  }

  /// The devices that were left out of a change, as nothing held their key: each reads nothing new until it is added
  /// again.
  func leftLine(_ keys: [String]) -> String? {
    guard !keys.isEmpty else { return nil }
    let names = keys.map { ledger.approverName($0) ?? local("card.unverified_name") }.joined(separator: ", ")
    return ServerLine.filled(word("audit_key.left_out"), ["device": names])
  }

  /// Before a change that wraps for other devices: their keys, when one is not held here. A revocation never waits long
  /// for it: a server that does not answer leaves that device out.
  func agreeKeys(for op: String, body: Value, signer key: String? = nil, atMost: Duration = .seconds(5)) async {
    guard let st = ledger.state, let me = key ?? device.keyID else { return }
    let need = st.wrapDevices(op: op, body: body, signer: me, now: now()).compactMap { st.approvers[$0]?.agreeSHA }
    guard need.contains(where: { agreePub($0) == nil }) else { return }
    let read = Task { await readAuditKeys(again: true) }
    let stop = Task { try? await Task.sleep(for: atMost); read.cancel() }
    await read.value
    stop.cancel()
  }
}
