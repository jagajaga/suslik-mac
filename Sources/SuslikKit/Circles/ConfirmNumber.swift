import CirclesCore
import Foundation

// feature: askers.confirm
/// "Confirm it's {person}" by number matching (design 13; PROTOCOL.md §7 "The confirmation code"), as Android has it
/// (suslik-android#79): nothing is typed. His tap on "Confirm it's {person}" signs that phone a nonce (`asker.nonce`,
/// with `asker.pending` when the log has not recorded the phone yet: the first fingerprint), so its invite page shows
/// the six digits `Asker.confirmationCode` makes of it. His screen then shows that number among two decoys; he asks
/// the person, on a call or face to face, which one they see and taps it. The right one signs `asker.confirm` (the
/// second fingerprint); a wrong one signs nothing, and that number is offered no more: he sends a new one, or removes
/// the phone.
///
/// The decoys and the places of all three come from the signed nonce alone, so every opening of the screen shows the
/// same three in the same order: opening it again never narrows down which one is real. They are offered only on the
/// device whose key signed that number (`Step.elsewhere`): a wrong tap is kept on that device alone, so on any other
/// (his iPhone beside his Mac, or this one with a new key after a reinstall) the same three would be a second guess,
/// one in two. There he sends a new number first.
public enum ConfirmNumber {
  /// How many numbers he chooses from: the real one and two decoys.
  public static let count = 3

  /// Fewest digit places in which any two of the numbers differ, so no decoy reads like a slip of the real one.
  static let apart = 3

  private static let decoys = Data("suslik confirm decoys v1".utf8)

  /// The three numbers he chooses from, in the order they are shown: the device's confirmation code and two decoys,
  /// all six digits and each `apart` places from the others, from [credPub], [asker] and the signed [nonce] alone (as
  /// Android makes them). Throws for a key or a nonce that can't be read.
  public static func choices(credPub: String, asker: String, nonce: String) throws -> [String] {
    let real = try Asker.confirmationCode(credPub: credPub, askerID: asker, nonce: nonce)
    let seed = Bytes.sha256(decoys + (try Bytes.unb64u(credPub)) + Data(asker.utf8) + (try Bytes.unb64u(nonce)))
    var out = [real]
    var i = 0
    while out.count < count {
      let d = sixDigits(Bytes.sha256(seed + Data([UInt8(ascii: "d"), UInt8(truncatingIfNeeded: i >> 8), UInt8(truncatingIfNeeded: i)])))
      if out.allSatisfy({ differ($0, d) >= apart }) { out.append(d) }
      i += 1
    }
    // the real one's place: from the seed as well, so it is where it was the last time the screen opened
    let at = Int(firstEight(Bytes.sha256(seed + Data([UInt8(ascii: "p")]))) % UInt64(count))
    out.removeFirst()
    out.insert(real, at: at)
    return out
  }

  private static func firstEight(_ d: Data) -> UInt64 { d.prefix(8).reduce(0) { $0 << 8 | UInt64($1) } }

  private static func sixDigits(_ d: Data) -> String {
    let s = String(firstEight(d) % 1_000_000)
    return String(repeating: "0", count: 6 - s.count) + s
  }

  /// In how many of their places [a] and [b] (as long as each other) have another digit.
  static func differ(_ a: String, _ b: String) -> Int { zip(a, b).filter { $0 != $1 }.count + abs(a.count - b.count) }

  /// Whether [tapped] is the number that phone shows.
  public static func right(credPub: String, asker: String, nonce: String, tapped: String) -> Bool {
    (try? Asker.confirmationCode(credPub: credPub, askerID: asker, nonce: nonce)) == tapped
  }

  /// Six digits as the invite page shows them, two groups of three ("418 907"): the gap a no-break space, so a number is
  /// never cut in two.
  public static func shown(_ digits: String) -> String {
    digits.count == 6 ? "\(digits.prefix(3))\u{00A0}\(digits.suffix(3))" : digits
  }

  // MARK: the phone and its step

  /// A phone that opened an invite, as this device's verified log knows it: whose it is comes from the log, never from
  /// an answer.
  public struct Phone: Equatable, Hashable, Identifiable, Sendable {
    public let asker: String
    public let person: String
    public let credSHA256: String
    public let credPub: String
    public var id: String { "\(asker) \(credSHA256)" }
  }

  /// The phone [cred] of [asker], or nil when it does not check out: the log has no such asker (or it is a peer), or no
  /// person for it, or names that key under another asker (`taken`), or [pub] (the server's) is not the key [cred]
  /// names. A phone the log has not recorded yet (desk-core's "registered") is one too: "Confirm it's {person}" records
  /// it first.
  public static func phone(_ ledger: CirclesLedger, asker: String, cred: String, pub: String?) -> Phone? {
    guard let a = ledger.askerFold[asker], !a.peer, let person = a.person, CirclesLedger.credOK(cred), let pub,
      !taken(ledger, asker: asker, cred: cred), (try? Asker.credentialHash(pub)) == cred
    else { return nil }
    return Phone(asker: asker, person: person, credSHA256: cred, credPub: pub)
  }

  /// Whether the verified log already names the key [cred] under an asker other than [asker] (another invite of the
  /// same person included): a server naming it here wants that phone recorded twice, and desk-core and desk-gate cut a
  /// key off for every asker that names it once it is, so one fingerprint would remove someone's confirmed phone.
  /// Nothing is signed for it.
  public static func taken(_ ledger: CirclesLedger, asker: String, cred: String) -> Bool {
    ledger.askerFold.contains { $0.key != asker && $0.value.creds[cred] != nil }
  }

  /// The phone [cred] of [asker] as the verified log has it, in desk-core's words for a device's state: "revoked" (the
  /// phone or the whole invite removed), "confirmed", "nonce_sent", "pending", or "registered" (the log does not name it
  /// yet). Their page colours and words a phone by this, never by the server's unsigned `state`.
  public static func logState(_ ledger: CirclesLedger, asker: String, cred: String) -> String {
    guard let a = ledger.askerFold[asker] else { return "registered" }
    if a.revoked { return "revoked" }
    switch a.creds[cred] {
    case .revoked: return "revoked"
    case .confirmed: return "confirmed"
    case .nonceSent: return "nonce_sent"
    case .pending: return "pending"
    case nil: return "registered"
    }
  }

  /// Where confirming a phone stands.
  public enum Step: Equatable, Sendable {
    /// No number sent to it yet: "Confirm it's {person}" sends one (the first fingerprint).
    case send
    /// A number is on that phone: he taps the one they see among three.
    case choose
    /// He tapped a wrong one for this number: it is offered no more; a new number, or the phone removed.
    case missed
    /// The number on that phone was signed by another of his devices (or by this one under a key it no longer has):
    /// its three are offered only there, so a wrong tap kept there is never a second guess here. A new number first.
    case elsewhere
    /// Confirmed: what it asks reaches him.
    case confirmed
    /// The phone or the whole invite was removed: nothing is left to confirm.
    case removed
  }

  /// The step [p] is at by the verified log, with the numbers he tapped wrong on this device ([missed]) and this
  /// device's approver key id ([me]): the three are this device's to offer only when its key signed that number.
  public static func step(_ ledger: CirclesLedger, _ p: Phone, missed: Missed, me: String?) -> Step {
    guard let a = ledger.askerFold[p.asker], !a.revoked, a.creds[p.credSHA256] != .revoked else { return .removed }
    if a.creds[p.credSHA256] == .confirmed { return .confirmed }
    guard let n = a.nonces[p.credSHA256] else { return .send }
    if missed.has(n) { return .missed }
    let last = lastNonce(ledger, p)
    return me != nil && last?.body["nonce"]?.string == n && last?.signer == me ? .choose : .elsewhere
  }

  /// The newest `asker.nonce` record for [p], or nil before the first.
  static func lastNonce(_ ledger: CirclesLedger, _ p: Phone) -> Chains.Record? {
    ledger.records("askers", op: "asker.nonce").last { $0.body["asker"]?.string == p.asker && $0.body["cred_sha256"]?.string == p.credSHA256 }
  }

  /// The number on that phone now (its newest nonce the log took), or nil before the first.
  public static func nonce(_ ledger: CirclesLedger, _ p: Phone) -> String? { ledger.askerFold[p.asker]?.nonces[p.credSHA256] }

  /// How many numbers were sent to that phone: from the second on, its page shows the new one by itself (suslik#297).
  public static func sent(_ ledger: CirclesLedger, _ p: Phone) -> Int {
    ledger.records("askers", op: "asker.nonce").filter { $0.body["asker"]?.string == p.asker && $0.body["cred_sha256"]?.string == p.credSHA256 }.count
  }

  // MARK: the numbers tapped wrong

  /// The numbers (their nonces) he tapped a wrong one for, on this device: kept, so leaving and opening the screen again
  /// gives no second try at the same three. The newest `kept` only; a new number is never among them. No other device
  /// offers those three (`Step.elsewhere`), so this device's list is the whole of it.
  public struct Missed: Codable, Equatable, Sendable {
    static let kept = 64
    private(set) var nonces: [String] = []

    public init() {}

    public func has(_ nonce: String) -> Bool { nonces.contains(nonce) }

    public mutating func add(_ nonce: String) {
      nonces.removeAll { $0 == nonce }
      nonces.append(nonce)
      if nonces.count > Self.kept { nonces.removeFirst(nonces.count - Self.kept) }
    }
  }
}

extension CirclesModel {
  /// A phone to confirm as the Questions tab shows it on top (`to_confirm`, suslik#259): a phone that opened someone's
  /// invite and that he has not confirmed, when it opened it, how many questions it asked that wait, and desk-core's
  /// line about them.
  public struct PhoneToConfirm: Identifiable, Equatable, Sendable {
    public let phone: ConfirmNumber.Phone
    public let openedAt: Int64?
    public let held: Int
    public let line: String?
    public var id: String { phone.id }
  }

  /// The phones to confirm, from the asks answer's `to_confirm`: only one the verified log names for that very person,
  /// whose key hashes to the one named and that no other asker has (ConfirmNumber.phone), and that is neither confirmed
  /// nor removed by the log.
  public var phonesToConfirm: [PhoneToConfirm] {
    (asksAnswer?["to_confirm"]?.array ?? []).compactMap { t in
      guard let asker = t["asker"]?.string, let cred = t["cred_sha256"]?.string,
        let p = ConfirmNumber.phone(ledger, asker: asker, cred: cred, pub: t["cred_pub"]?.string ?? credPubs[cred]),
        p.person == t["person"]?.string, ![.confirmed, .removed].contains(confirmStep(p))
      else { return nil }
      // desk-core counts {n} in; the name is this app's to fill (the server has none)
      let line = ServerLine.filled(t, ["person": personName(p.person)]).flatMap { OneLine.clean($0) }
      return PhoneToConfirm(phone: p, openedAt: t["opened_at"]?.int, held: Int(t["held"]?.int ?? 0), line: line)
    }
  }

  /// When the phone [cred] of [asker] opened their invite, as the askers answer has it (its `registered_at`).
  public func deviceRegistered(asker: String, cred: String) -> Int64? {
    (askersAnswer?["people"]?.array ?? []).lazy.flatMap { $0["devices"]?.array ?? [] }
      .first { $0["asker"]?.string == asker && $0["cred_sha256"]?.string == cred }?["registered_at"]?.int
  }

  /// A device's second line on their page: its state in desk-core's words, the verified log's where the server's line
  /// says another (`line.device.<state>`), then its key's fingerprint.
  public func deviceLogLine(_ d: Value, credSHA256 h: String) -> String {
    let st = ConfirmNumber.logState(ledger, asker: d["asker"]?.string ?? "", cred: h)
    let said = d["state"]?.string == st || CirclesModel.deviceCopied(d) ? ServerLine.filled(d) ?? "" : word("line.device.\(st)")
    return [said, Self.credPrint(h)].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// The phone [cred] of [asker] to confirm, its key the one given or the askers answer's (ConfirmNumber.phone).
  public func confirmPhone(asker: String, cred: String, pub: String? = nil) -> ConfirmNumber.Phone? {
    ConfirmNumber.phone(ledger, asker: asker, cred: cred, pub: pub ?? credPubs[cred])
  }

  /// Where confirming [p] stands, by the verified log, this device's wrong taps and its own key.
  public func confirmStep(_ p: ConfirmNumber.Phone) -> ConfirmNumber.Step {
    ConfirmNumber.step(ledger, p, missed: confirmMissed, me: device.keyID)
  }

  /// The three numbers to tap for [p]: only while this device's own number is on that phone (`.choose`), else none.
  public func confirmChoices(_ p: ConfirmNumber.Phone) -> [String] {
    guard confirmStep(p) == .choose, let n = ConfirmNumber.nonce(ledger, p) else { return [] }
    return (try? ConfirmNumber.choices(credPub: p.credPub, asker: p.asker, nonce: n)) ?? []
  }

  /// A key's fingerprint as the device rows show it: the first 8 hex digits of its hash, two groups ("4F2A 91C0").
  public nonisolated static func credPrint(_ cred: String) -> String {
    let h = cred.prefix(8).uppercased()
    return h.count == 8 ? "\(h.prefix(4)) \(h.suffix(4))" : String(h)
  }

  /// "Priya Nair: Send a number to their phone 4F2A 91C0", the words he confirms before a number goes; "Confirm device
  /// 4F2A 91C0" only for the real confirm.
  func phoneReason(_ p: ConfirmNumber.Phone, _ word: String) -> String {
    "\(personName(p.person)): \(self.word(word)) \(Self.credPrint(p.credSHA256))"
  }

  /// "Confirm it's {person}", "Send a new number": a number for that phone (the first, or a new one), signed as
  /// `asker.nonce`, with `asker.pending` the first time (sendNonce). Sent at once or not at all, so "it is on that
  /// phone" is true once it is done. Never for a phone that is confirmed or removed. → whether it was sent.
  @discardableResult
  public func sendNumber(_ p: ConfirmNumber.Phone) async -> Bool {
    guard canApprove, confirmPhone(asker: p.asker, cred: p.credSHA256, pub: p.credPub) == p,
      ![.confirmed, .removed].contains(confirmStep(p))
    else { return false }
    return await sendNonce(asker: p.asker, credSHA256: p.credSHA256, reason: phoneReason(p, "sendNumber"))
  }

  /// Commit before reveal (spec §9.1 point 5): the credential hash is signed first (`asker.pending`), and only then a
  /// fresh 64-bit nonce (`asker.nonce`), both in one envelope, so nothing can be tuned to match the code. Never for a key
  /// the log names under another asker (desk-core would cut it off for both), nor one it has confirmed or removed.
  @discardableResult
  func sendNonce(asker: String, credSHA256: String, reason: String) async -> Bool {
    let state = ledger.devices(asker)[credSHA256]
    guard CirclesLedger.credOK(credSHA256), !ConfirmNumber.taken(ledger, asker: asker, cred: credSHA256), ![.confirmed, .revoked].contains(state),
      ledger.person(ofAsker: asker) != nil, !ledger.askerRevoked(asker)
    else { return false }
    let obj = asker
    let base = ledger.version("askers", obj)
    let nonce = Bytes.b64u(Bytes.random(8))
    var leaves: [Value] = []
    if state == nil {
      leaves.append(Envelope.changeLeaf(chain: "askers", op: "asker.pending", obj: obj, baseVersion: base,
                                        body: ["asker": .text(asker), "cred_sha256": .text(credSHA256)]))
    }
    leaves.append(Envelope.changeLeaf(chain: "askers", op: "asker.nonce", obj: obj, baseVersion: base + leaves.count,
                                      body: ["asker": .text(asker), "cred_sha256": .text(credSHA256), "nonce": .text(nonce), "ts": .int(now())]))
    let done = await signedWrite(op: Self.op(leaves), leaves: leaves, path: "api/v1/askers/\(asker)/nonce", target: asker, reason: reason,
                                 queueOffline: false) != nil
    await loadAskers()
    return done
  }

  /// What became of a number he tapped.
  public enum Tapped: Equatable, Sendable {
    /// The right one: `asker.confirm` signed, and the phone is confirmed.
    case confirmed
    /// A wrong one: nothing signed, and these three are offered no more.
    case missed
    /// Not taken: these three are not this device's to offer now, a tap is already on its way, or the signature was
    /// cancelled or refused (the three are back for him to tap again).
    case nothing
  }

  /// A number tapped among the three for [nonce]: the right one signs `asker.confirm` (confirmDevice); a wrong one signs
  /// nothing, and is kept at once on this device, so leaving the screen gives no second try at the same three. Only the
  /// first tap on these three counts, and only while they are this device's to offer (`Step.choose`) for this very
  /// number.
  public func tapNumber(_ p: ConfirmNumber.Phone, nonce: String, _ digits: String) async -> Tapped {
    guard canApprove, confirmStep(p) == .choose, ConfirmNumber.nonce(ledger, p) == nonce, confirmTapping.insert(nonce).inserted else { return .nothing }
    defer { confirmTapping.remove(nonce) }
    guard ConfirmNumber.right(credPub: p.credPub, asker: p.asker, nonce: nonce, tapped: digits) else {
      confirmMissed.add(nonce)
      saveConfirmMissed()
      return .missed
    }
    return await confirmDevice(p) ? .confirmed : .nothing
  }

  /// `asker.confirm` for [p]: only for the key the verified log names under that very asker with a number sent to it
  /// (`nonce_sent`), never one another asker has. → whether it was signed and the server took it.
  func confirmDevice(_ p: ConfirmNumber.Phone) async -> Bool {
    guard ledger.devices(p.asker)[p.credSHA256] == .nonceSent, !ConfirmNumber.taken(ledger, asker: p.asker, cred: p.credSHA256),
      ledger.person(ofAsker: p.asker) == p.person
    else { return false }
    let done = await signedWrite(op: "asker.confirm", leaves: [leaf("askers", "asker.confirm", p.asker, ["asker": .text(p.asker), "cred_sha256": .text(p.credSHA256)])],
                                 path: "api/v1/askers/\(p.asker)/confirm", target: p.asker, reason: phoneReason(p, "confirmDevice"), queueOffline: false) != nil
    await loadAskers()
    await loadAsks()
    return done && ledger.devices(p.asker)[p.credSHA256] == .confirmed
  }

  /// "Remove this phone", "{person} sees none of these": that device revoked (`asker.revoke`), so nothing it asked
  /// reaches him. Never a key the log names under another asker.
  public func removePhone(_ p: ConfirmNumber.Phone) async {
    guard canSign("asker.revoke"), !ConfirmNumber.taken(ledger, asker: p.asker, cred: p.credSHA256), confirmStep(p) != .removed else { return }
    await revoke(asker: p.asker, credSHA256: p.credSHA256)
    await loadAsks()
  }

  var confirmMissedFile: URL? { files?.appendingPathComponent("circles-missed.json") }

  func saveConfirmMissed() {
    guard let f = confirmMissedFile, let d = try? JSONEncoder().encode(confirmMissed) else { return }
    try? d.write(to: f, options: [.atomic, KeptFile.protection])
  }

  static func loadConfirmMissed(_ f: URL) -> ConfirmNumber.Missed {
    (try? Data(contentsOf: f)).flatMap { try? JSONDecoder().decode(ConfirmNumber.Missed.self, from: $0) } ?? ConfirmNumber.Missed()
  }
}

extension AskCard {
  /// Whether the phone that asked this is one the verified log has not confirmed (`deviceConfirmed`), whatever the
  /// ready code says: a first ask is from such a phone as often as not. Nothing goes to it: no Send, no Edit, no parts,
  /// no polite no, no batch, nothing automatic, and `decisionLeaves` refuses to sign one. The card offers "Confirm it's
  /// {person}" and Decline only.
  public var awaitsConfirm: Bool { verified && !deviceConfirmed }
}

extension CirclesModel {
  /// "Confirm it's {person}"'s words as desk-core has them since suslik#301 (frontdesk/core_words.json), held here as
  /// placeholders (as `pendingWords`) until the vendored core_words.json has them: word(_:) reads desk-core's own the
  /// moment an answer carries them, and CirclesWordsGuardTests fails once the vendored copy has one.
  nonisolated public static let pendingConfirmWords: [String: [String: String]] = [
    "confirm.again": ["en": "Send a new number",
                      "ru": "Отправить новое число"],
    "confirm.call": ["en": "Call {person} and ask which number they see",
                     "ru": "Позвоните и спросите, какое число видит {person}"],
    "confirm.call.note": ["en": "Or meet. Not by message: anyone with the link could send you the number.",
                          "ru": "Или при встрече. Не перепиской: число может прислать любой, у кого есть ссылка."],
    "confirm.done": ["en": "Confirmed: this is {person}'s phone",
                     "ru": "{person}: телефон подтверждён"],
    "confirm.done.note": ["en": "Questions from this phone can be answered now.",
                          "ru": "Теперь на вопросы с этого телефона можно отвечать."],
    "confirm.elsewhere": ["en": "That number was sent from another of your devices",
                          "ru": "Это число отправлено с другого вашего устройства"],
    "confirm.elsewhere.note": ["en": "Its three numbers are shown only there. To confirm on this device, send a new number.",
                               "ru": "Три числа к нему показаны только там. Чтобы подтвердить на этом устройстве, отправьте новое число."],
    "confirm.foot": ["en": "Only one of these numbers is on that phone. If {person} sees none of them, the phone isn't {person}'s.",
                     "ru": "На том телефоне только одно из этих чисел. Если {person} не видит ни одного, телефон чужой."],
    "confirm.missed": ["en": "That isn't the number on that phone",
                       "ru": "На том телефоне другое число"],
    "confirm.missed.note": ["en": "Nothing was confirmed. Send a new number and ask again, or remove this phone.",
                            "ru": "Ничего не подтверждено. Отправьте новое число и спросите ещё раз или удалите этот телефон."],
    "confirm.none": ["en": "{person} sees none of these",
                     "ru": "{person} не видит ни одного из этих\u{00A0}чисел"],
    "confirm.remove": ["en": "Remove this phone",
                       "ru": "Удалить этот телефон"],
    "confirm.removed": ["en": "This phone was removed",
                        "ru": "Этот телефон удалён"],
    "confirm.removed.note": ["en": "Nothing it asks reaches you. To let {person} ask again, send them a new invite from their page.",
                             "ru": "Его вопросы до вас не дойдут. {person}: чтобы снова можно было спрашивать, отправьте новое приглашение на странице человека."],
    "confirm.removes": ["en": "Suslik removes that phone. Nothing it asked reaches you.",
                        "ru": "Суслик удалит тот телефон. Его вопросы до вас не дойдут."],
    "confirm.send": ["en": "Send a number to that phone",
                     "ru": "Отправьте на тот телефон число"],
    "confirm.send.note": ["en": "It shows on the invite page open on that phone.",
                          "ru": "Оно появится на странице приглашения на том телефоне."],
    "confirm.sendIt": ["en": "Send the number",
                       "ru": "Отправить число"],
    "confirm.sent": ["en": "A number is now on that phone's screen",
                     "ru": "Число уже на экране того телефона"],
    "confirm.sent.done": ["en": "A number was sent to that phone",
                          "ru": "На тот телефон было отправлено число"],
    "confirm.sentAgain": ["en": "A new number is on that phone's screen",
                          "ru": "На экране того телефона новое число"],
    "confirm.taken": ["en": "{person}: this phone's key is already on another invite in your circles, so it can't be confirmed here. Nothing was sent to it.",
                      "ru": "{person}: ключ этого телефона уже есть в другом приглашении в ваших кругах, поэтому подтвердить его здесь нельзя. На него ничего не отправлено."],
    "confirm.tap": ["en": "Tap the same number here",
                    "ru": "Нажмите здесь то же число"],
    "confirm.unknown": ["en": "Suslik can't check this phone's key, so it can't be confirmed. Remove it and send them a new invite.",
                        "ru": "Суслик не может проверить ключ этого телефона, поэтому подтвердить его нельзя. Удалите его и отправьте новое приглашение."],
    "sendNumber": ["en": "Send a number to their phone",
                   "ru": "Отправить число на их телефон"],
  ]
}
