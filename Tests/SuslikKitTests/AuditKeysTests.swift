import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

// feature: approvers.manage
// feature: approvers.recovery
// The audit keys as the app passes them on (frontdesk/PROTOCOL.md §14): after a removal, a new recovery code or the
// cancel of one, what is sealed to him opens on the devices that stay and on no other; a lost key or a lost answer never
// stops a removal or loses a code. The demo server checks what comes beside each change as desk-core does. Every name
// is invented.

@MainActor @Suite(.serialized) struct AuditKeysTests {
  static func inForce(_ s: CirclesServer, _ d: ApproverDevice) async throws -> Bool {
    let pub = await s.demo.auditPub()
    return try d.auditSeeds().contains { try Seal.publicKey(seed: $0) == pub }
  }
  static func key(_ m: CirclesModel, _ name: String) throws -> String {
    try #require(m.ledger.state?.approvers.keys.first { m.ledger.approverName($0) == name })
  }
  /// Adds a device named [name] as the sheets do. → its model.
  static func add(_ name: String, to server: CirclesServer, by owner: CirclesModel) async throws -> CirclesModel {
    let m = CirclesModel(backend: server.demo, device: try CirclesSigningTests.newDevice(), local: LocalWords(lang: "en"))
    await m.loadState()
    let code = try #require(await m.offerThisDevice()), found = try #require(await owner.takePending(code: code))
    #expect(await owner.addApprover(pub: found.pub, agreementPub: found.agree, name: name), "\(owner.notice?.text ?? "")")
    #expect(await owner.sendPins(secret: found.secret))
    #expect(await m.takePins())
    return m
  }

  // MARK: a removal

  /// A removed device opens nothing sealed afterwards; the one that removed it and the one that stays open it all, and
  /// so does a device added later, the older items too.
  @Test func aRemovalChangesTheAuditKeyForTheDevicesThatStay() async throws {
    let server = CirclesServer(lang: "en"), owner = await circlesModel(server), direct = DirectLog()
    owner.direct = direct.post
    let stays = try await Self.add("Alex's iPad", to: server, by: owner), goes = try await Self.add("Alex's old phone", to: server, by: owner)
    let first = await server.demo.auditPub()
    await owner.removeApprover(try Self.key(owner, "Alex's old phone"))
    let second = await server.demo.auditPub()
    #expect(owner.notice == nil && first != second)
    await stays.loadAsks()
    await goes.loadLogs()
    #expect(try await Self.inForce(server, owner.device))
    #expect(try await Self.inForce(server, stays.device))
    #expect(try await Self.inForce(server, goes.device) == false)
    #expect(stays.auditKeyLine == nil && stays.digestQuestions.count == 2 && stays.refusedQuestions == 0, "sealed to the new key, and opened")
    // what went straight to the asker page is the signed envelope alone: the wraps are desk-core's
    let sent = try #require(direct.posts.first { $0.op == "approver.revoke" }), wire = try Value.parse(json: sent.wire)
    let gone = try #require(goes.device.keyID)
    #expect(wire["wraps"] == nil && server.bodies("api/v1/approvers/\(gone)").last?["wraps"] != nil)
    let later = try await Self.add("Alex's new phone", to: server, by: owner)
    #expect(later.device.auditSeeds() == owner.device.auditSeeds() && later.device.auditSeeds().count == 2)
  }

  /// The server's 422 `bad_wraps` (another device changed meanwhile): the chain and the keys are read again, the change is
  /// made and signed again once, under the one confirmation. Refused again, its words show.
  @Test func wrapsForOtherDevicesAreMadeAgainOnce() async throws {
    let refused = GatewayError(status: 422, message: "Read the keys again.", body: Data(#"{"error":"Read the keys again.","code":"bad_wraps"}"#.utf8))
    for twice in [false, true] {
      let server = CirclesServer(lang: "en"), m = await circlesModel(server), phone = try await CirclesTests.phone(m), direct = DirectLog(.later)
      m.direct = direct.post
      let asked = Mutexed(0)
      m.device.demoPrompt = { _ in asked.add() }
      server.refuseNext(twice ? [refused, refused] : [refused])
      await m.removeApprover(phone)
      let sent = server.bodies("api/v1/approvers/\(phone)"), pubs = sent.compactMap { $0["leaves"]?.array?.first?["leaf"]?["body"]?["audit_pub"]?.string }
      #expect(sent.count == 2 && Set(pubs).count == 2 && asked.value == 1, "made again, with a key of its own: \(sent.count)")
      #expect((m.notice?.text == "Read the keys again.") == twice)
      #expect((m.ledger.state?.approvers[phone]?.revokedAt != nil) != twice)
      #expect(direct.ops().contains("approver.revoke"), "the asker page was told whatever desk-core said")
    }
  }

  /// Another device of his came in after he opened the page: the removal it makes the server refuse is signed again only
  /// under a confirmation that names that device, as it stays and gets the new key. Cancelled, nothing more goes.
  @Test(arguments: [false, true]) func aDeviceThatCameInIsNamedBeforeARemovalIsMadeAgain(cancels: Bool) async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), phone = try Self.key(m, "Alex's iPhone"), said = Said()
    let elsewhere = CirclesModel(backend: server, device: m.device, local: LocalWords(lang: "en"))
    await elsewhere.loadState()
    await elsewhere.loadAsks()
    let ipad = try await Self.add("Alex's iPad", to: server, by: elsewhere)
    m.device.demoPrompt = { r in
      said.add(r)
      if cancels, r.contains("Alex's iPad") { throw ApproverDevice.Failure.cancelled }
    }
    await m.removeApprover(phone)
    #expect(said.all == ["Remove device: Alex's iPhone", "Remove device: Alex's iPhone. Added meanwhile: Alex's iPad. It will be able to read what comes next."])
    #expect(server.bodies("api/v1/approvers/\(phone)").count == (cancels ? 1 : 2))
    #expect(m.notice?.text == (cancels ? m.word("sign.cancelled") : nil))
    await m.loadLogs()
    #expect((m.ledger.state?.approvers[phone]?.revokedAt != nil) != cancels)
    await ipad.loadLogs()
    #expect(try await Self.inForce(server, ipad.device))
  }

  /// One the log has already and the page he tapped did not: named in the first confirmation, and not asked about twice.
  @Test func aDeviceThePageDidNotShowIsNamedAtOnce() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), phone = try Self.key(m, "Alex's iPhone"), seen = Set(m.approverKeys), said = Said()
    _ = try await Self.add("Alex's iPad", to: server, by: m)
    m.device.demoPrompt = { said.add($0) }
    server.refuseNext([GatewayError(status: 422, message: "Again.", body: Data(#"{"error":"Again.","code":"bad_wraps"}"#.utf8))])
    await m.removeApprover(phone, seen: seen)
    #expect(said.all == ["Remove device: Alex's iPhone. Added meanwhile: Alex's iPad. It will be able to read what comes next."])
    #expect(server.bodies("api/v1/approvers/\(phone)").count == 2 && m.ledger.state?.approvers[phone]?.revokedAt != nil)
  }

  // MARK: a device added again

  /// The chain takes a key once, for good: a removed device offers new ones when it is added again, and still opens what
  /// was sealed while it was in. One that is in keeps its keys.
  @Test func aRemovedDeviceIsAddedAgainWithNewKeys() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), other = try await Self.add("Alex's iPad", to: server, by: m)
    let old = try #require(other.device.keyID), agree = try other.device.agreementPub(), seeds = other.device.auditSeeds()
    _ = await other.offerThisDevice()
    #expect(try other.device.keyID == old && other.device.agreementPub() == agree)
    await m.removeApprover(old)
    // the server saying so is not enough: the log verified here has to
    _ = await other.offerThisDevice()
    #expect(other.device.keyID == old)
    await other.loadLogs()
    #expect(other.banner == "banner.revoked")
    let code = try #require(await other.offerThisDevice()), found = try #require(await m.takePending(code: code)), new = try #require(other.device.keyID)
    #expect(new != old && found.agree != agree && other.device.auditSeeds() == seeds)
    #expect(await m.addApprover(pub: found.pub, agreementPub: found.agree, name: "Alex's iPad"), "\(m.notice?.text ?? "")")
    #expect(await m.sendPins(secret: found.secret))
    #expect(await other.takePins())
    #expect(other.canApprove && other.banner == nil && other.device.auditSeeds().starts(with: seeds))
    #expect(try await Self.inForce(server, other.device))
  }

  /// The answer to an addition lost, or either app closed before the pins went: the device is in, so the next try only
  /// sends them.
  @Test func aDeviceThatIsInOnlyNeedsItsPins() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), d = try CirclesSigningTests.newDevice()
    let new = CirclesModel(backend: server.demo, device: d, local: LocalWords(lang: "en"))
    await new.loadState()
    for n in 1...2 {
      let code = try #require(await new.offerThisDevice()), f = try #require(await m.takePending(code: code))
      server.loseAnswers(n == 1 ? 1 : 0)
      #expect(await m.addApprover(pub: f.pub, agreementPub: f.agree, name: "Alex's iPad") == (n == 2))
      #expect(server.bodies("api/v1/approvers").count == 1, "try \(n)")
      if n == 2 { #expect(await m.sendPins(secret: f.secret)) }
    }
    #expect(await new.takePins())
    #expect(try new.canApprove && d.auditSeeds() == m.device.auditSeeds())
  }

  /// The same for the recovery code; and it adds a removed device again.
  @Test func theRecoveryCodeAddsADeviceOnceAndARemovedOneAgain() async throws {
    let server = CirclesServer(lang: "en", recoverable: true), m = await circlesModel(server), code = try TypedCode.encode(DemoCircles.recoveryCode)
    let d = try CirclesSigningTests.newDevice(), found = CirclesModel(backend: server, device: d, local: LocalWords(lang: "en"))
    await found.loadState()
    server.loseAnswers(1)
    #expect(await found.recover(code: code) != nil)
    #expect(await found.recover(code: code) == nil)
    #expect(server.bodies("api/v1/approvers").count == 1 && found.canApprove)
    let old = try #require(d.keyID)
    await m.loadLogs()
    await m.removeApprover(old)
    #expect(await found.recover(code: code) == nil)
    #expect(d.keyID != old && found.canApprove)
    #expect(try await Self.inForce(server, d))
  }

  /// A keychain that does not answer is not an empty one: nothing is made, and nothing written over what may be there.
  @Test func aKeychainThatDoesNotAnswerIsNotEmpty() throws {
    let locked: Int32 = -25308
    for agreeReadable in [false, true] {
      let wrote = Mutexed(0)
      let d = ApproverDevice(store: .init(read: { account in
        if agreeReadable, account == "agree-v1" { return Data([1]) }
        throw ApproverDevice.Failure.keychain(locked)
      }, write: { _, _ in wrote.add() }, delete: { _ in wrote.add() }), demo: false)
      for make in [{ _ = try d.ensure() }, { _ = try d.agreementPub() }, { try d.keepAudit([Data(count: 32)]) }, { try d.renew() }] as [() throws -> Void] {
        #expect(throws: ApproverDevice.Failure.keychain(locked)) { try make() }
      }
      #expect(wrote.value == 0 && d.auditSeeds().isEmpty && d.pinnedFingerprint == nil)
    }
  }

  /// A removal the asker page took: "your server refused it" only when the server said so, not when it only failed.
  @Test func aRemovalTheServerRefusedSaysSoOnItsRow() async throws {
    for (status, word) in [(403, "narrow.server_refused"), (503, "narrow.page")] {
      let server = CirclesServer(lang: "en"), m = await circlesModel(server), phone = try await CirclesTests.phone(m), direct = DirectLog()
      m.direct = direct.post
      m.narrowings.learn("ask.example.net")
      server.refuseWrites(GatewayError(status: status, message: "No.", body: Data(#"{"error":"No.","code":"x"}"#.utf8)))
      await m.removeApprover(phone)
      #expect(await CirclesSigningTests.until { m.narrowLines.first?.detail == m.word(word) }, "\(status): \(m.narrowLines)")
      #expect(m.narrowLines.first?.refused == (status == 403) && m.narrowLines.first?.confirmed == (status == 503), "\(status)")
      let sent = try #require(direct.posts.first { $0.op == "approver.revoke" })
      let auditPub = try #require(Value.parse(json: sent.wire)["leaves"]?.array?.first?["leaf"]?["body"]?["audit_pub"]?.string)
      #expect(m.device.auditSeeds().contains { (try? Seal.publicKey(seed: $0)) == auditPub }, "the new seed was kept before sending")
    }
  }

  /// A device whose key the server lost: wrapped from the copy this device verified before. With no copy it is left out,
  /// the removal goes through all the same, and he is told which device it is; that device says so itself.
  @Test func aLostKeyNeverStopsARemoval() async throws {
    for copy in [true, false] {
      let dir = CirclesSigningTests.folder()
      defer { try? FileManager.default.removeItem(at: dir) }
      let server = CirclesServer(lang: "en"), adder = await circlesModel(server)
      let ipad = try await Self.add("Alex's iPad", to: server, by: adder), key = try #require(ipad.device.keyID)
      if !copy { await server.demo.loseAgreeKey(key) }
      let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true), files: dir, local: LocalWords(lang: "en"))
      await m.loadState()
      await m.loadAsks()
      if copy { await server.demo.loseAgreeKey(key) }
      // opened again: the copies are on disk
      let again = CirclesModel(backend: server, device: m.device, files: dir, local: LocalWords(lang: "en"))
      await again.loadState()
      await again.loadAsks()
      let phone = try Self.key(again, "Alex's iPhone")
      await again.removeApprover(phone)
      #expect(again.ledger.state?.approvers[phone]?.revokedAt != nil, "\(again.notice?.text ?? "")")
      await ipad.loadLogs()
      #expect(try await Self.inForce(server, ipad.device) == copy)
      #expect((again.notice?.text.contains("Alex's iPad") == true) != copy && (ipad.auditKeyLine != nil) != copy)
    }
  }

  /// The kept copies are checked against the hash they are kept under each time: the file proves nothing, and keys the
  /// chain never named are never kept.
  @Test func aChangedCopyIsNoKey() async throws {
    let url = CirclesSigningTests.folder().appendingPathComponent(CirclesModel.agreeFile)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let a = try Seal.publicKey(seed: Data(repeating: 1, count: 32)), b = try Seal.publicKey(seed: Data(repeating: 2, count: 32))
    let sha = try #require(DeviceKeys.sha(a)), other = try #require(DeviceKeys.sha(b))
    CirclesModel.saveAgree([sha: a, other: a], to: url)
    #expect(CirclesModel.loadAgree(from: url) == [sha: a])
    let m = await circlesModel(CirclesServer(lang: "en"))
    m.rememberAgree([a])
    #expect(m.agreePub(sha) == nil, "a key unnamed by the chain is never kept")
  }

  // MARK: the recovery code

  /// The new code is typed back before anything is sent; with the answer lost the chain says whether the rotation landed,
  /// and until it does the code is kept and the same rotation can be sent again.
  @Test func aNewCodeIsTypedBackBeforeItIsSentAndOutlivesALostAnswer() async throws {
    let server = CirclesServer(lang: "en", recoverable: true), m = await circlesModel(server)
    let path = "api/v1/approvers/recovery/rotate", current = try TypedCode.encode(DemoCircles.recoveryCode)
    #expect(await m.newRecovery(current: try TypedCode.encode(Data(repeating: 1, count: 16))) == nil && m.notice?.bad == true)
    let n = try #require(await m.newRecovery(current: current))
    #expect(server.bodies(path).isEmpty && n.code != current)
    #expect(await m.rotate(n, typedBack: current) == .differs)
    #expect(server.bodies(path).isEmpty, "another code than the one shown: nothing goes")
    // the network is down: not sent, and nothing lost
    server.down()
    #expect(await m.rotate(n, typedBack: n.code) == .unknown(m.needsServer))
    server.down(false)
    // taken, and the answer lost: the chain has it
    server.loseAnswers(1)
    #expect(await m.rotate(n, typedBack: n.code) == .done)
    let sent = server.bodies(path).count
    #expect(m.ledger.state?.rotations.count == 1 && m.banner == "banner.rotation_pending")
    #expect(await m.rotate(n, typedBack: n.code) == .done)
    #expect(server.bodies(path).count == sent, "it is there already: not sent twice")
    // the blob and the new recovery key's wrap hold every audit key, the new one last
    let body = try #require(server.bodies(path).last), blob = try DCBOR.decode(Bytes.unb64u(try #require(body["blob"]?.string)))
    let (contents, derived) = try Recovery.openBlob(blob, code: TypedCode.decode(n.code)), seeds = try contents.auditSeeds.map { try Bytes.unhex($0) }
    let wraps = try #require(DeviceKeys.Wraps(body["wraps"]))
    #expect(seeds.count == 2 && seeds[0] == ApproverDevice.demoAuditSeed)
    let wrap = try #require(wraps.recovery[DeviceKeys.sha(derived.recoveryPub)!])
    #expect(try DeviceKeys.open(wrap, seed: derived.recoverySeed, purpose: "audit") == seeds)
    #expect(m.device.auditSeeds() == seeds && m.auditKeyLine == nil, "held already, though it is in force only in a day")
    #expect(try await Self.inForce(server, m.device))
  }

  /// A device that came in since he asked for the new code is named before the code goes out, and the same one then goes.
  @Test func aNewCodeNamesADeviceThatCameInFirst() async throws {
    let server = CirclesServer(lang: "en", recoverable: true), m = await circlesModel(server), path = "api/v1/approvers/recovery/rotate"
    var n = try #require(await m.newRecovery(current: try TypedCode.encode(DemoCircles.recoveryCode)))
    let elsewhere = CirclesModel(backend: server, device: m.device, local: LocalWords(lang: "en"))
    await elsewhere.loadState()
    await elsewhere.loadAsks()
    let key = try #require(try await Self.add("Alex's iPad", to: server, by: elsewhere).device.keyID)
    #expect(await m.rotate(n, typedBack: n.code) == .came([key]))
    #expect(server.bodies(path).isEmpty && m.cameLine([key]) == "Added meanwhile: Alex's iPad. It will be able to read what comes next.")
    n.seen.insert(key)
    #expect(await m.rotate(n, typedBack: n.code) == .done)
  }

  /// A removal is made elsewhere while he types the new code back: its audit key is not among those the new code was made
  /// with, and the new code's recovery key is given it all the same, so the new code opens what is sealed to it.
  @Test func aNewCodeGetsTheKeyOfARemovalMadeWhileItWasTypedBack() async throws {
    let server = CirclesServer(lang: "en", recoverable: true), m = await circlesModel(server), path = "api/v1/approvers/recovery/rotate"
    let phone = try Self.key(m, "Alex's iPhone")
    let n = try #require(await m.newRecovery(current: try TypedCode.encode(DemoCircles.recoveryCode)))
    let before = await server.demo.auditPub()
    let elsewhere = CirclesModel(backend: server, device: m.device, local: LocalWords(lang: "en"))
    await elsewhere.loadState()
    await elsewhere.loadAsks()
    await elsewhere.removeApprover(phone)
    let removal = await server.demo.auditPub()
    #expect(elsewhere.notice == nil && removal != before, "\(elsewhere.notice?.text ?? "")")
    #expect(try !n.held.contains { try Seal.publicKey(seed: $0) == removal }, "the code was made before the removal")
    #expect(await m.rotate(n, typedBack: n.code) == .done, "\(m.notice?.text ?? "")")
    let body = try #require(server.bodies(path).last), blob = try DCBOR.decode(Bytes.unb64u(try #require(body["blob"]?.string)))
    let (_, derived) = try Recovery.openBlob(blob, code: TypedCode.decode(n.code))
    let wraps = try #require(DeviceKeys.Wraps(body["wraps"]))
    let wrap = try #require(wraps.recovery[DeviceKeys.sha(derived.recoveryPub)!])
    let given = try DeviceKeys.open(wrap, seed: derived.recoverySeed, purpose: "audit")
    #expect(try given.contains { try Seal.publicKey(seed: $0) == removal }, "the new code's recovery key holds the removal's audit key")
    #expect(Set(m.device.auditSeeds()).isSubset(of: Set(given)), "and every other one this device holds")
  }

  /// A cancelled rotation sets an audit key its recovery code never gets, in force at once, and gives the code in force
  /// every one.
  @Test func cancellingANewCodeLeavesItNothingToRead() async throws {
    let server = CirclesServer(lang: "en", recoverable: true), m = await circlesModel(server)
    let n = try #require(await m.newRecovery(current: try TypedCode.encode(DemoCircles.recoveryCode)))
    #expect(await m.rotate(n, typedBack: n.code) == .done)
    let seq = try #require(m.ledger.state?.rotations.first?.seq)
    await m.cancelRotation(seq: seq)
    #expect(m.ledger.state?.rotations.first?.cancelled == true && m.banner == nil, "\(m.notice?.text ?? "")")
    #expect(try await Self.inForce(server, m.device))
    let w = try #require(DeviceKeys.Wraps(server.bodies("api/v1/approvers/recovery/cancel").last?["wraps"]))
    let inForce = try #require(DeviceKeys.sha(m.ledger.state?.recoveryPub))
    #expect(Set(w.recovery.keys) == [inForce] && w.devices.count == 2)
    // the old code still recovers, with every audit key
    let d = try CirclesSigningTests.newDevice(), found = CirclesModel(backend: server, device: d, local: LocalWords(lang: "en"))
    await found.loadState()
    #expect(await found.recover(code: try TypedCode.encode(DemoCircles.recoveryCode)) == nil)
    #expect(d.auditSeeds() == m.device.auditSeeds() && d.auditSeeds().count == 3)
  }

  /// The digest's questions and the reason of a held answer, sealed by the server to the key in force, and what it
  /// sealed to the keys before ([sealed]): all of it opens here.
  private func opensAll(_ m: CirclesModel, _ server: CirclesServer, _ sealed: inout [String], _ when: String) async throws {
    let pub = await server.demo.auditPub()
    for purpose in ["digest", "verdict"] { sealed.append("\(purpose) \(try Seal.seal(to: pub, purpose: purpose, Data(purpose.utf8)))") }
    await m.loadAsks()
    #expect(m.digestQuestions.count == 2 && m.refusedQuestions == 0 && m.auditKeyLine == nil, "\(when): the questions")
    let c = try #require(m.cards.first { $0.parts.first?.intent == "other" })
    let body = try #require(await m.checkOwnerBody(c, text: "I'm at the clinic with Marco Rossi, \(when).", lang: "en").checking)
    let v = try #require(await m.verdict(c, body: body))
    #expect(v.held && v.names == ["Marco Rossi"] && v.contours == ["ct_hq4m7xke"], "\(when): the reason")
    for s in sealed {
      let p = s.split(separator: " ").map(String.init)
      #expect((try? Seal.open(seeds: m.device.auditSeeds(), purpose: p[0], p[1])) == Data(p[0].utf8), "\(when): an older \(p[0])")
    }
  }

  /// A new recovery code counts a day later, and can be cancelled: while it waits, once it counts, and after a cancel,
  /// the device that made it and the other one open the questions and the held reasons from before and after.
  @Test(arguments: [false, true]) func aNewCodeNeverLocksADeviceOut(cancelled: Bool) async throws {
    let server = CirclesServer(lang: "en", recoverable: true), m = await circlesModel(server)
    let other = try await Self.add("Alex's iPad", to: server, by: m)
    var mine: [String] = [], theirs: [String] = []
    try await opensAll(m, server, &mine, "before")
    try await opensAll(other, server, &theirs, "before")
    let first = await server.demo.auditPub()
    let n = try #require(await m.newRecovery(current: try TypedCode.encode(DemoCircles.recoveryCode)))
    #expect(await m.rotate(n, typedBack: n.code) == .done)
    #expect(await server.demo.auditPub() == first, "the server seals to the key before until the day is over")
    try await opensAll(m, server, &mine, "while it waits")
    try await opensAll(other, server, &theirs, "while it waits")
    if cancelled {
      await m.cancelRotation(seq: try #require(m.ledger.state?.rotations.first?.seq))
      #expect(await server.demo.auditPub() != first)
    } else {
      let later = Int64(Date().timeIntervalSince1970 * 1000) + 25 * 3_600_000
      (m.now, other.now) = ({ later }, { later })
      #expect(try await server.demo.settle(at: later) != first, "the new one counts now")
      await m.loadState()
      await other.loadState()
    }
    let when = cancelled ? "after the cancel" : "after the day"
    try await opensAll(m, server, &mine, when)
    try await opensAll(other, server, &theirs, when)
    #expect(mine.count == 6 && theirs.count == 6)
  }

  // MARK: a removal made with the recovery code

  /// Someone with his recovery code is removing his iPhone: until it counts, a device of his own three days in keeps it,
  /// under a confirmation that names it. The iPhone approves again, and gets the audit key it missed while it waited.
  @Test func aDeviceRemovedWithTheRecoveryCodeIsKept() async throws {
    let server = CirclesServer(lang: "en"), said = Said()
    await server.demo.show(.removal)
    let m = await circlesModel(server), phone = try Self.key(m, "Alex's iPhone"), path = "api/v1/approvers/recovery/cancel"
    #expect(m.approverMark(phone) == "suspended" && m.approverLine(phone) != nil && m.device.auditSeeds().count == 2)
    let seq = try #require(m.stoppableRemoval(phone)), mine = try #require(m.device.keyID)
    #expect(m.stoppableRemoval(mine) == nil, "only the one being removed")
    m.device.demoPrompt = { said.add($0) }
    await m.keepApprover(phone)
    #expect(said.all == ["Keep this device: Alex's iPhone"] && m.notice == nil, "\(m.notice?.text ?? "")")
    let sent = try #require(server.bodies(path).last), wraps = try #require(DeviceKeys.Wraps(sent["wraps"]))
    #expect(server.bodies(path).count == 1 && sent["leaves"]?.array?.first?["leaf"]?["body"]?["seq"]?.int == Int64(seq))
    #expect(m.ledger.state?.suspended(phone) == false && m.approverMark(phone) == nil && m.stoppableRemoval(phone) == nil)
    #expect(Array(wraps.devices.keys) == [phone] && wraps.recovery.isEmpty)
    let wrap = try #require(wraps.devices[phone])
    #expect(try DeviceKeys.open(wrap, seed: Data(repeating: 0x5C, count: 32), purpose: "device") == m.device.auditSeeds())
    // nothing left to keep: a second tap sends nothing
    await m.keepApprover(phone)
    #expect(server.bodies(path).count == 1)
  }

  /// Not offered to a device added less than three days ago, nor once the removal counts, nor without one; and cancelled,
  /// it sends nothing.
  @Test func onlyADeviceThreeDaysInKeepsAnother() async throws {
    let server = CirclesServer(lang: "en")
    await server.demo.show(.removal)
    let m = await circlesModel(server), phone = try Self.key(m, "Alex's iPhone"), path = "api/v1/approvers/recovery/cancel"
    let ipad = try await Self.add("Alex's iPad", to: server, by: m)
    await ipad.loadLogs()
    #expect(ipad.canApprove && ipad.approverMark(phone) == "suspended" && ipad.stoppableRemoval(phone) == nil)
    await ipad.keepApprover(phone)
    m.device.demoPrompt = { _ in throw ApproverDevice.Failure.cancelled }
    await m.keepApprover(phone)
    #expect(server.bodies(path).isEmpty && m.stoppableRemoval(phone) != nil)
    let start = Int64(Date().timeIntervalSince1970 * 1000)
    for (hours, open) in [(70, true), (72, false)] as [(Int64, Bool)] {
      m.now = { start + hours * 3_600_000 }
      #expect((m.stoppableRemoval(phone) != nil) == open, "\(hours) hours from now")
    }
    let plain = await circlesModel(CirclesServer(lang: "en")), other = try Self.key(plain, "Alex's iPhone")
    #expect(plain.stoppableRemoval(other) == nil)
  }

  // MARK: writes that wait

  /// A change the server fails on every time is shown, and discarding it lets the next one go; a stop never waits for it.
  @Test func aWriteThatNeverGoesIsShownAndDiscarded() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), direct = DirectLog()
    m.direct = direct.post
    server.refuseWrites(GatewayError(status: 500, message: "Broken."))
    let circle = try #require(m.ledger.circleIDs.first)
    await m.setAuto(circle, "availability", on: true)
    await m.setOwnerName("Alexa", lang: "en")
    let rows = m.waitingLines
    #expect(rows.count == 1 && rows.first?.title == m.circleName(circle) && rows.first?.detail == m.word("narrow.waiting"), "the first in line: \(rows)")
    for _ in 0..<2 { await m.queue.flush(server) }
    #expect(m.waitingLines.first?.detail == m.word("write.stuck") && m.word("write.stuck") != m.word("narrow.waiting"), "after three tries: \(m.waitingLines)")
    await m.stopAll()
    #expect(await CirclesSigningTests.until { m.narrowLines.first?.confirmed == true }, "the asker page has it while the server fails")
    server.refuseWrites(nil)
    let before = server.writes.count
    m.discard(try #require(rows.first?.id))
    #expect(await CirclesSigningTests.until { m.queue.isEmpty })
    #expect(server.writes.count == before + 2 && m.waitingLines.isEmpty, "the stop and the name, not the switch")
    await m.loadLogs()
    #expect(m.ledger.ownerName == "Alexa" && m.ledger.stopAll && !m.ledger.autoOn(circle, "availability"))
  }

  /// With no connection, or a server that is down, a change only waits, however often it was tried: nothing failed on it.
  @Test func aWriteWithNoServerIsNotCalledStuck() async throws {
    for e in [GatewayError(status: 0, message: "", urlCode: .notConnectedToInternet), GatewayError(status: 503, message: "Down."), GatewayError(status: 502, message: "")] {
      let server = CirclesServer(lang: "en"), m = await circlesModel(server)
      server.refuseWrites(e)
      await m.setOwnerName("Alexa", lang: "en")
      for _ in 0..<4 { await m.queue.flush(server) }
      let w = try #require(m.queue.pending.first)
      #expect(w.tries >= 4 && w.failed == nil && m.waitingLines.map(\.detail) == [m.word("narrow.waiting")], "\(e.status)")
    }
  }

  /// A decision the server never took ends with its 24 hours: said, its card open again, and what follows it goes; the
  /// same when the app was closed meanwhile.
  @Test func aDecisionEndsWithItsDay() async throws {
    let dir = CirclesSigningTests.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), d = ApproverDevice(service: "test", demo: true)
    let m = CirclesModel(backend: server, device: d, files: dir, local: LocalWords(lang: "en"))
    await m.loadState()
    await m.loadAsks()
    let card = try #require(m.readyCards.first)
    server.refuseWrites(GatewayError(status: 500, message: "Broken."))
    await m.send(card)
    await m.setOwnerName("Alexa", lang: "en")
    #expect(m.queue.pending.count == 2 && m.decidedHere == [card.ask])
    m.queue.expire(now: Date().addingTimeInterval(86_399 - 60))
    #expect(m.queue.pending.count == 2)
    m.dismissNotice()
    m.queue.expire(now: Date().addingTimeInterval(86_401))
    #expect(m.queue.pending.map(\.kind) == [.change] && m.decidedHere.isEmpty && m.notice?.text == m.word("queue.expired"))
    // left on disk by an app that was closed for a day
    let url = dir.appendingPathComponent("late.json")
    var old = SignedWrite(kind: .decide, method: "POST", path: "api/v1/asks/decisions", body: [:], target: card.ask)
    old.at = Date().addingTimeInterval(-90_000)
    try JSONEncoder().encode([old]).write(to: url)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("b"), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: url, to: dir.appendingPathComponent("b/circles-queue.json"))
    let late = CirclesModel(backend: server, device: d, files: dir.appendingPathComponent("b"), local: LocalWords(lang: "en"))
    #expect(late.queue.isEmpty)
    await late.loadState()
    #expect(late.notice?.text == late.word("queue.expired"))
  }
}

/// A count a @Sendable closure adds to.
final class Mutexed: @unchecked Sendable {
  private let lock = NSLock()
  private var n: Int
  init(_ n: Int) { self.n = n }
  func add() { lock.withLock { n += 1 } }
  var value: Int { lock.withLock { n } }
}
