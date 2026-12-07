import CryptoKit
import Foundation
import Testing
@testable import SuslikKit

/// A software P-256 key standing in for the Secure Enclave: counts the prompts, can be cancelled.
final class TestSigner: SecretsSigner, @unchecked Sendable {
  let key: P256.Signing.PrivateKey
  var made = true
  var cancel = false
  private(set) var prompts: [String] = []
  private(set) var forgot = false
  init(_ key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) { self.key = key }
  var spki: String { SecretsOps.spki(x963: key.publicKey.x963Representation)!.base64EncodedString() }
  func publicKey() async -> String? { made ? spki : nil }
  func ensureKey() async throws -> String { made = true; return spki }
  func sign(_ payload: String, reason: String) async throws -> String? {
    prompts.append(reason)
    return cancel ? nil : try key.signature(for: Data(payload.utf8)).derRepresentation.base64EncodedString()
  }
  func forget() async { forgot = true; made = false }
}

/// A backend that answers the Secrets routes with what the test scripts, and records every change it is sent.
final class ScriptedSecrets: SectionsBackend, @unchecked Sendable {
  var overview: SecretsOverview
  var sent: [(payload: String, key: String, sig: String?)] = []
  /// What each change carried beside its payload (`secret`), nil for none.
  var secrets: [String?] = []
  var answers: [Result<Data, GatewayError>] = []
  var states: [Data] = []
  init(overview: SecretsOverview) { self.overview = overview }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    switch (method, path) {
    case ("GET", "api/v1/secrets"): return overviewJSON()
    case ("POST", "api/v1/secrets/changes"):
      let b = try #require(try JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any])
      sent.append((b["payload"] as? String ?? "", b["key"] as? String ?? "", b["sig"] as? String))
      secrets.append(b["secret"] as? String)
      return try (answers.isEmpty ? .success(Data(#"{"id":"x","state":"done","ok":true,"message":"Done."}"#.utf8)) : answers.removeFirst()).get()
    case ("GET", _) where path.hasPrefix("api/v1/secrets/changes/"):
      return states.isEmpty ? Data(#"{"id":"x","state":"done","ok":true,"message":"Done.","apply":{"state":"applied","keys":[],"message":"applied"}}"#.utf8) : states.removeFirst()
    default: throw GatewayError(status: 404, message: "not here")
    }
  }

  func overviewJSON() -> Data {
    let o: [String: Any] = ["thisDevice": ["id": overview.deviceId, "name": "Mac"],
                            "secrets": overview.secrets.map { ["key": $0.key, "set": $0.set, "kind": $0.kind, "format": ["hint": $0.hint, "pattern": $0.pattern]] },
                            "devices": overview.devices.map { ["id": $0.id, "name": $0.name] }, "stepUp": ["unsigned": Array(SecretsOps.unsigned)]]
    return try! JSONSerialization.data(withJSONObject: o)
  }

  static func error(_ status: Int, _ code: String, _ message: String, _ extra: [String: Any] = [:]) -> Result<Data, GatewayError> {
    var b: [String: Any] = ["error": message, "code": code]
    b.merge(extra) { $1 }
    return .failure(GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: b)))
  }
}

// feature: secrets.step_up
@Suite struct SecretsSigningTests {
  struct Golden: Decodable {
    var privateKeyHex: String, x963Hex: String, spki: String, keyId: String, payload: String, nodeSig: String, swiftSig: String
  }
  /// Made by Fixtures/secrets/make.mjs with the gateway's own verifySignature and keyId (src/secrets.js, PR #51): a
  /// fake key, the docs' example change, a signature Node made, and one this code made that the gateway verified.
  static let golden: Golden = try! JSONDecoder().decode(Golden.self, from: Data(contentsOf: URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().appendingPathComponent("Fixtures/secrets/golden.json")))

  static func hex(_ s: String) -> Data { Data(stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! }) }

  @Test func payloadIsTheGoldenText() {
    let p = SecretsOps.payload(id: "3f9c2a7be1d04c55a8e1", op: "secret.set", args: ["key": "TEST_DUMMY_KEY", "value": "not-a-real-value-1234"],
                               ts: 1_763_553_600_000, nonce: "q8Zr1xV0bP3mK7tYw2Lc9A", device: 42)
    #expect(p == Self.golden.payload)
  }

  @Test func spkiAndKeyIdAreTheGatewaysAndItsSignaturesVerify() throws {
    let key = try P256.Signing.PrivateKey(rawRepresentation: Self.hex(Self.golden.privateKeyHex))
    #expect(key.publicKey.x963Representation == Self.hex(Self.golden.x963Hex))
    let spki = try #require(SecretsOps.spki(x963: key.publicKey.x963Representation))
    #expect(spki.base64EncodedString() == Self.golden.spki)
    #expect(SecretsOps.keyId(spki: spki) == Self.golden.keyId)
    let data = Data(Self.golden.payload.utf8)
    let pub = try P256.Signing.PublicKey(derRepresentation: spki)
    #expect(pub.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: Data(base64Encoded: Self.golden.nodeSig)!), for: data), "Node's signature")
    #expect(pub.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: Data(base64Encoded: Self.golden.swiftSig)!), for: data), "ours, checked by the gateway")
    // A fresh one of ours, in the format the gateway reads (DER).
    let fresh = try key.signature(for: data).derRepresentation
    let freshSig = try P256.Signing.ECDSASignature(derRepresentation: fresh)
    #expect(fresh.first == 0x30)
    #expect(pub.isValidSignature(freshSig, for: data))
    #expect(!pub.isValidSignature(freshSig, for: Data(Self.golden.payload.replacingOccurrences(of: "1234", with: "1235").utf8)))
    if let out = ProcessInfo.processInfo.environment["SUSLIK_GOLDEN_SIG"] {
      try fresh.base64EncodedString().write(toFile: out, atomically: true, encoding: .utf8)
    }
  }

  @Test func spkiIsHeaderPlusThePointAndNothingElse() throws {
    for _ in 0..<20 {
      let k = P256.Signing.PrivateKey().publicKey
      let spki = try #require(SecretsOps.spki(x963: k.x963Representation))
      #expect(spki == k.derRepresentation, "what SecKeyCopyExternalRepresentation gives + the header = SubjectPublicKeyInfo")
      #expect(spki.count == 91 && spki.prefix(26) == SecretsOps.spkiHeader)
    }
    let k = P256.Signing.PrivateKey().publicKey
    #expect(SecretsOps.spki(x963: k.compressedRepresentation) == nil)
    #expect(SecretsOps.spki(x963: k.rawRepresentation) == nil)
    #expect(SecretsOps.spki(x963: Data(repeating: 4, count: 64)) == nil)
  }

  @Test func payloadShape() throws {
    let card: [String: Any] = ["number": "4242424242424242", "exp": "12/30", "address": ["city": "Zürich/ZH", "line1": "Bahnhofstr. 1"]]
    let p = SecretsOps.payload(id: "ab", op: "pay.save", args: ["card": card, "enabled": true, "monthly": "400"], ts: 1_700_000_000_000, nonce: "n", device: 7)
    #expect(p.hasPrefix(#"{"args":{"card":{"address":{"city":"Zürich/ZH","line1":"Bahnhofstr. 1"},"exp":"12/30","number":"4242424242424242"},"enabled":true,"monthly":"400"},"device":7,"#))
    #expect(!p.contains(" ") || p.contains("Bahnhofstr. 1"), "compact")
    #expect(SecretsOps.newId().range(of: "^[a-f0-9]{20}$", options: .regularExpression) != nil)
    #expect(SecretsOps.newNonce().range(of: "^[A-Za-z0-9_-]{24}$", options: .regularExpression) != nil)
    #expect(Set((0..<50).map { _ in SecretsOps.newNonce() }).count == 50)
    #expect(SecretsOps.unsigned == ["pay.off", "approval.deny", "selfadmin.lock"])
    #expect(SecretsOps.all.count == 28 && SecretsOps.all.suffix(3) == ["backup.key.export", "backup.key.confirm", "backup.destination"] && SecretsOps.all.contains("addon.rollback"))
    #expect(SecretsOps.all.contains("backup.copy.on") && SecretsOps.needsSignature("backup.copy.on") && SecretsOps.needsSignature("backup.copy.pause"))
  }
}

// feature: secrets.keys
@Suite struct SecretsParsingTests {
  @Test func readsTheLiveShape() throws {
    let o = try SecretsOverview.parse(Data("""
    {"generated":1795076000,"panelUrl":"https://suslik.example.com/secrets/","thisDevice":{"id":78,"name":"Mac"},
     "secrets":[{"key":"ANTHROPIC_API_KEY","description":"REQUIRED — the model","required":true,"set":true,"last4":"x9Qa","kind":"secret","restartsAssistant":true,
                 "format":{"hint":"","pattern":""},"changed":{"at":1795000000,"by":"app:Pixel 9"}},
                {"key":"SLACK_USER_TOKEN_ACME","description":"","required":false,"set":false,"last4":null,"kind":"slack_user_token","restartsAssistant":false,
                 "format":{"hint":"starts with xoxp-","pattern":"^xoxp-[A-Za-z0-9-]{20,250}$"},"changed":null}],
     "google":{"configured":true,"scopes":["calendar","gmail"],"connectUrl":"https://suslik.example.com/secrets/?oauth=start&label={label}",
               "labelPattern":"^[a-z][a-z0-9_]{0,15}$","labelHint":"nick","needs":[],"lastResult":{"ok":false,"message":"token exchange HTTP 500: {","at":1795028552},
               "accounts":[{"label":"work","email":"a@b.c","linked":true,"linkedAt":1792456090,"tokenKey":"GOOGLE_REFRESH_TOKEN_WORK","reloginUrl":"https://x/?label=work"}]},
     "slack":{"createAppUrl":"https://api.slack.com/apps","steps":["one","two"],"notNeeded":"xapp","labelPattern":"^[a-z][a-z0-9_]{0,15}$","labelHint":"",
              "workspaces":[{"label":"acme","linked":true,"team":"Acme","user":"me","linkedAt":1,"scopes":31,"canWrite":true,"lastResult":null,"connectUrl":null,
                             "keys":{"userToken":"SLACK_USER_TOKEN_ACME","clientId":"SLACK_CLIENT_ID_ACME","clientSecret":"SLACK_CLIENT_SECRET_ACME"}}]},
     "apply":{"state":"applied","at":1795076375,"keys":["TEST_DUMMY_KEY"],"message":"applied","source":"app"},
     "devices":[{"id":"f2c5abafdd46cfc3","name":"Mac","enrolled":1795000000}],
     "stepUp":{"windowSec":300,"unsigned":["pay.off","approval.deny","selfadmin.lock"],"enroll":"totp"}}
    """.utf8))
    #expect(o.deviceId == 78 && o.secrets.count == 2 && o.apiKeys.map(\.key) == ["ANTHROPIC_API_KEY"])
    #expect(o.secrets[0].last4 == "x9Qa" && o.secrets[0].changedBy == "app:Pixel 9" && o.secrets[0].restartsAssistant)
    #expect(o.secrets[1].last4 == nil && o.secrets[1].pattern.hasPrefix("^xoxp"))
    #expect(o.google.connectURL(label: "home")?.absoluteString == "https://suslik.example.com/secrets/?oauth=start&label=home")
    #expect(o.google.connectURL(label: "Home Account") == nil)
    #expect(o.google.lastResult?.ok == false && o.slack.workspaces[0].scopes == 31 && o.apply?.finished == true)
    #expect(o.enrolled(keyB64: SecretsSigningTests.golden.spki) && !o.enrolled(keyB64: nil))
  }

  @Test func formatCheckAsHeTypes() {
    #expect(SecretFormat.check("", pattern: "") == .empty)
    #expect(SecretFormat.check("sk-ant-abc", pattern: "") == .ok)
    #expect(SecretFormat.check("abc\ndef", pattern: "") == .unusable)
    #expect(SecretFormat.check("abc\u{2028}", pattern: "") == .unusable)
    #expect(SecretFormat.check(String(repeating: "a", count: 8193), pattern: "") == .unusable)
    #expect(SecretFormat.check("xapp-1-A0-123", pattern: "^xoxp-[A-Za-z0-9-]{20,250}$") == .mismatch)
    #expect(SecretFormat.check("xoxp-" + String(repeating: "a1", count: 15), pattern: "^xoxp-[A-Za-z0-9-]{20,250}$") == .ok)
    #expect(SecretFormat.check("1234567890.1234567890", pattern: "^\\d+\\.\\d+$") == .ok)
    #expect(SecretsLabel.normalize(" Work-Mail ") == "work_mail" && SecretsLabel.valid("work_mail") && !SecretsLabel.valid("1work"))
  }

  // feature: connect.whatsapp
  /// Set on a WhatsApp phone the server's list does not have yet opens its sheet anyway (the server takes the key),
  /// named by the number's last four digits and checked as the server checks it; any other unlisted key does not.
  @Test func anUnlistedWhatsAppPhoneKeyCanBeSet() throws {
    let o = SecretsOverview(deviceId: 31, secrets: [SecretKey(key: "TEST_DUMMY_KEY", hint: "listed")])
    #expect(o.settable("TEST_DUMMY_KEY")?.hint == "listed", "a listed key as it is listed")
    let k = try #require(o.settable("WHATSAPP_DECRYPTION_KEY_447700900456"))
    #expect(k.kind == "secret" && !k.set && k.name == "WhatsApp backup key (+0456)" && !k.name.contains("900456"))
    #expect(k.pattern == ConnectFormat.whatsAppKeyPattern && k.hint == "64 characters, 0-9 and a-f")
    #expect(o.settable("WHATSAPP_DECRYPTION_KEY") != nil, "the first phone's too, when the list lacks it")
    for other in ["OPENAI_API_KEY", "WHATSAPP_DECRYPTION_KEY_12", "SLACK_USER_TOKEN_WORK"] { #expect(o.settable(other) == nil, "\(other)") }
  }

  @Test func errorCodes() {
    func p(_ status: Int, _ code: String, _ extra: [String: Any] = [:]) -> SecretsProblem {
      guard case .failure(let e) = ScriptedSecrets.error(status, code, "the server's own words", extra) else { fatalError() }
      return SecretsProblem(e)
    }
    #expect(p(501, "not_enabled") == .unavailable)
    #expect(p(403, "owner_only") == .unavailable)
    #expect(p(403, "wrong_device") == .refused("the server's own words"))
    #expect(p(401, "device_not_enrolled") == .notEnrolled("the server's own words"))
    #expect(p(400, "step_up_expired") == .confirmAgain("the server's own words"))
    #expect(p(409, "replayed") == .confirmAgain("the server's own words"))
    #expect(p(401, "step_up_invalid") == .refused("the server's own words"))
    #expect(p(401, "step_up_required") == .refused("the server's own words"))
    #expect(p(429, "rate_limited", ["retryAfterSec": 42]) == .rateLimited("the server's own words", seconds: 42))
    #expect(p(502, "panel_error") == .tryLater("the server's own words"))
    #expect(p(503, "panel_unreachable") == .tryLater("the server's own words"))
    #expect(p(400, "bad_request") == .failed("the server's own words"))
    #expect(p(400, "unknown_op") == .failed("the server's own words"))
    #expect(p(401, "") == .signedOut("the server's own words"))
    // No network, no answer: the contract's words (feature: offline.cache), with Try Again.
    #expect(SecretsProblem(GatewayError(status: 0, message: "offline")) == .tryLater("You're offline. This page hasn't been saved on this device yet."))
    #expect(SecretsProblem(GatewayError.timedOut(after: 15)) == .tryLater("The server didn't answer in 15 s."))
    #expect(p(400, "bad_request").message == "the server's own words", "shown as the server wrote it")
  }
}

// feature: secrets.apply_status
@MainActor @Suite struct SecretsModelTests {
  static let value = "sk-test-NOT-A-REAL-KEY-7c1e0f3a9b"

  func enrolled(_ signer: TestSigner) -> ScriptedSecrets {
    ScriptedSecrets(overview: SecretsOverview(deviceId: 31, secrets: [SecretKey(key: "TEST_DUMMY_KEY")],
                                              devices: [DeviceKey(id: SecretsOps.keyId(keyB64: signer.spki)!, name: "Mac")]))
  }

  /// Every string the model holds, however deep (its overview, status, everything Mirror can reach).
  static func strings(in value: Any, depth: Int = 0) -> [String] {
    if depth > 12 { return [] }
    if let s = value as? String { return [s] }
    // Not into the test's own backend and signer (they record what was sent on purpose).
    return Mirror(reflecting: value).children.filter { depth > 0 || !["backend", "signer"].contains($0.label ?? "") }
      .flatMap { strings(in: $0.value, depth: depth + 1) }
  }

  @Test func aTypedValueIsSentOnceAndKeptNowhere() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    let model = SecretsModel(backend: backend, signer: signer, pollEvery: 0.01, pollFor: 60)
    await model.load()
    let entry = SecretEntry()
    entry.value = Self.value
    #expect(await model.setSecret("TEST_DUMMY_KEY", from: entry, reason: "set TEST_DUMMY_KEY") == .done)
    #expect(entry.value.isEmpty, "the field is emptied once the value was sent")
    #expect(backend.sent.count == 1 && backend.sent[0].payload.contains(Self.value), "sent exactly once, inside the signed payload")
    try await Task.sleep(nanoseconds: 100_000_000)
    let held = Self.strings(in: model)
    #expect(held.count > 3, "it reads the model: \(held.count) strings")
    #expect(!held.contains(where: { $0.contains(Self.value) }), "the model keeps no copy (no payload, no args)")
    let message = model.status?.message ?? ""
    #expect(!message.contains(Self.value), "status: \(message)")
  }

  // feature: connect.whatsapp
  /// A WhatsApp backup key pasted as WhatsApp shows it (groups, upper-case letters, a line break) goes as its 64
  /// lower-case hex characters, as the server saves it. (An invented key.)
  @Test func aWhatsAppKeyIsSentNormalised() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    let model = SecretsModel(backend: backend, signer: signer)
    await model.load()
    let key = String(repeating: "0123456789abcdef", count: 4)
    let entry = SecretEntry()
    entry.value = stride(from: 0, to: 64, by: 16).map { i in
      stride(from: i, to: i + 16, by: 4).map { String(Array(key.uppercased())[$0..<$0 + 4]) }.joined(separator: " ")
    }.joined(separator: "-\n")
    #expect(await model.setSecret("WHATSAPP_DECRYPTION_KEY_447700900456", from: entry, reason: "r") == .done)
    #expect(backend.sent.count == 1 && backend.sent[0].payload.contains("\"value\":\"\(key)\""), "\(backend.sent.first?.payload ?? "")")
  }

  @Test func aCancelledPromptSendsNothingAndKeepsTheField() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    signer.cancel = true
    let model = SecretsModel(backend: backend, signer: signer)
    await model.load()
    let entry = SecretEntry()
    entry.value = Self.value
    #expect(await model.setSecret("TEST_DUMMY_KEY", from: entry, reason: "r") == .cancelled)
    #expect(backend.sent.isEmpty && entry.value == Self.value, "nothing left the Mac; he can confirm again without retyping")
  }

  @Test func aRefusedValueIsClearedToo() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    backend.answers = [ScriptedSecrets.error(401, "step_up_invalid", "The confirmation does not match this change; confirm again")]
    let model = SecretsModel(backend: backend, signer: signer)
    await model.load()
    let entry = SecretEntry()
    entry.value = Self.value
    #expect(await model.setSecret("TEST_DUMMY_KEY", from: entry, reason: "r") == .refused)
    #expect(entry.value.isEmpty && model.status?.message == "The confirmation does not match this change; confirm again")
  }

  @Test func theCardIsClearedAfterSending() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    let model = SecretsModel(backend: backend, signer: signer)
    await model.load()
    let card = CardEntry()
    card.number = "4242 4242 4242 4242"; card.exp = "12/30"; card.cvc = "123"; card.name = "A B"; card.line1 = "Street 1"
    card.city = "Zürich"; card.postal = "8001"; card.country = "CH"
    #expect(card.problem == nil)
    #expect(await model.saveCard(card, extra: [:], reason: "r") == .done)
    #expect(card.isEmpty)
    #expect(backend.sent[0].payload.contains("\"op\":\"card.save\"") && backend.sent[0].payload.contains("4242424242424242"))
    #expect(!Self.strings(in: model).contains(where: { $0.contains("4242424242424242") || $0.contains("\"cvc\"") }))
  }

  @Test func confirmsAgainOnceWhenTheServerSaysReplayedOrExpired() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    backend.answers = [ScriptedSecrets.error(409, "replayed", "This confirmation was used already")]
    let model = SecretsModel(backend: backend, signer: signer)
    await model.load()
    #expect(await model.send(SecretChange("pay.on", reason: "turn payments on")) == .done)
    #expect(signer.prompts.count == 2 && backend.sent.count == 2)
    let (a, b) = (try JSONSerialization.jsonObject(with: Data(backend.sent[0].payload.utf8)) as! [String: Any],
                  try JSONSerialization.jsonObject(with: Data(backend.sent[1].payload.utf8)) as! [String: Any])
    #expect(a["nonce"] as? String != b["nonce"] as? String && a["id"] as? String != b["id"] as? String, "a new payload")
    // Twice in a row: said, not looped.
    backend.answers = [ScriptedSecrets.error(400, "step_up_expired", "This confirmation is too old; confirm again"),
                       ScriptedSecrets.error(400, "step_up_expired", "This confirmation is too old; confirm again")]
    #expect(await model.send(SecretChange("pay.on", reason: "r")) == .refused)
    #expect(backend.sent.count == 4 && model.status?.message == "This confirmation is too old; confirm again")
  }

  @Test func notEnrolledAsksToSetUp() async throws {
    let signer = TestSigner()
    let backend = ScriptedSecrets(overview: SecretsOverview(deviceId: 31))
    let model = SecretsModel(backend: backend, signer: signer)
    await model.load()
    #expect(await model.send(SecretChange("secret.clear", ["key": "X"], reason: "r")) == .refused)
    #expect(model.wantsEnrollment && backend.sent.isEmpty && signer.prompts.isEmpty, "known before asking: no prompt, nothing sent")
    // The server says so (a key forgotten from another device meanwhile).
    let b2 = enrolled(signer)
    b2.answers = [ScriptedSecrets.error(401, "device_not_enrolled", "This device is not set up for changes; set it up with your authenticator code first")]
    let m2 = SecretsModel(backend: b2, signer: signer)
    await m2.load()
    #expect(await m2.send(SecretChange("pay.on", reason: "r")) == .refused)
    #expect(m2.wantsEnrollment && m2.status?.message.hasPrefix("This device is not set up") == true)
  }

  @Test func rateLimitedWaitsWithoutAsking() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    backend.answers = [ScriptedSecrets.error(429, "rate_limited", "Too many changes; try again later", ["retryAfterSec": 30])]
    let model = SecretsModel(backend: backend, signer: signer)
    await model.load()
    #expect(await model.send(SecretChange("pay.on", reason: "r")) == .refused)
    #expect(model.waitSeconds > 25 && model.status?.message == "Too many changes; try again later")
    #expect(await model.send(SecretChange("pay.on", reason: "r")) == .refused)
    #expect(backend.sent.count == 1 && signer.prompts.count == 1, "the next one is held on the Mac")
  }

  @Test func unsignedOpsAskNothing() async throws {
    let signer = TestSigner()
    let backend = ScriptedSecrets(overview: SecretsOverview(deviceId: 31))   // not even set up
    let model = SecretsModel(backend: backend, signer: signer)
    await model.load()
    for op in ["pay.off", "selfadmin.lock", "approval.deny"] {
      #expect(await model.send(SecretChange(op, op == "approval.deny" ? ["id": "a", "digest": "d"] : [:], reason: "")) == .done)
    }
    #expect(signer.prompts.isEmpty && backend.sent.count == 3 && backend.sent.allSatisfy { $0.sig == nil })
  }

  @Test func followsTheApplyUntilApplied() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    backend.answers = [.success(Data(#"{"id":"3f9c2a7be1d04c55a8e1","state":"waiting"}"#.utf8))]
    backend.states = [
      Data(#"{"id":"3f9c2a7be1d04c55a8e1","state":"done","ok":true,"message":"Saved (the assistant is not restarted).","apply":{"state":"staged","keys":["TEST_DUMMY_KEY"],"message":"waiting for the host to apply it"}}"#.utf8),
      Data(#"{"id":"3f9c2a7be1d04c55a8e1","state":"done","ok":true,"message":"Saved (the assistant is not restarted).","apply":{"state":"applying","keys":["TEST_DUMMY_KEY"],"message":"applying"}}"#.utf8),
      Data(#"{"id":"3f9c2a7be1d04c55a8e1","state":"done","ok":true,"message":"Saved (the assistant is not restarted).","apply":{"state":"applied","keys":["TEST_DUMMY_KEY"],"message":"applied (nothing restarted)"}}"#.utf8),
    ]
    let model = SecretsModel(backend: backend, signer: signer, pollEvery: 0.01, pollFor: 60)
    await model.load()
    #expect(await model.send(.setSecret("TEST_DUMMY_KEY", value: "v-1234", reason: "r")) == .done)
    #expect(model.status?.message == "Saved (the assistant is not restarted)." && model.status?.working == true && model.status?.apply?.state == "staged")
    await until("the change applied") { model.status?.working != true }
    #expect(model.status?.apply?.state == "applied" && model.status?.working == false && model.status?.ok == true)
  }

  @Test func aFailedApplyIsShownAsFailed() async throws {
    let signer = TestSigner(), backend = enrolled(signer)
    backend.answers = [.success(Data(#"{"id":"ab12ab12ab12ab12","state":"done","ok":true,"message":"Saved.","apply":{"state":"staged","keys":["K"]}}"#.utf8))]
    backend.states = [Data(#"{"id":"ab12ab12ab12ab12","state":"done","ok":true,"message":"Saved.","apply":{"state":"failed","keys":["K"],"message":"the gateway did not come back"}}"#.utf8)]
    let model = SecretsModel(backend: backend, signer: signer, pollEvery: 0.01, pollFor: 60)
    await model.load()
    #expect(await model.send(SecretChange("secret.clear", ["key": "K"], reason: "r")) == .done)
    await until("the change applied") { model.status?.working != true }
    #expect(model.status?.ok == false && model.status?.apply?.message == "the gateway did not come back")
  }

  @Test func theDemoServerChecksLikeTheGateway() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let signer = TestSigner()
    let model = SecretsModel(backend: demo, signer: signer, pollEvery: 0.01, pollFor: 60)
    await model.load()
    #expect(model.overview?.secrets.isEmpty == false && model.payments?.card?.last4 == "4242" && model.selfAdmin?.pending.count == 3)
    #expect(!model.enrolled)
    #expect(await model.enroll(code: "000000", name: "Mac", reason: "r") == .refused, "a wrong code")
    #expect(await model.enroll(code: DemoSecrets.code, name: "Mac", reason: "r") == .done)
    #expect(model.enrolled && model.status?.message == "This Mac is set up.")
    let entry = SecretEntry()
    entry.value = "dummy-value-9z9z"
    #expect(await model.setSecret("TEST_DUMMY_KEY", from: entry, reason: "r") == .done)
    await until("the change applied") { model.status?.working != true }
    #expect(model.status?.apply?.state == "applied")
    #expect(model.overview?.key("TEST_DUMMY_KEY")?.set == true && model.overview?.key("TEST_DUMMY_KEY")?.last4 == "9z9z")
    #expect(await model.send(SecretChange("secret.clear", ["key": "TEST_DUMMY_KEY"], reason: "r")) == .done)
    await until("the change applied") { model.status?.working != true }
    #expect(model.overview?.key("TEST_DUMMY_KEY")?.set == false)
    // A bad signature, a refusal the server makes.
    await demo.refuseNextChange(status: 429, code: "rate_limited", extra: ["retryAfterSec": 5])
    #expect(await model.send(SecretChange("pay.on", reason: "r")) == .refused && model.waitSeconds > 0)
    // Forgetting this Mac drops its key here too.
    let id = try #require(model.thisKeyId)
    let m2 = SecretsModel(backend: demo, signer: signer)
    await m2.load()
    #expect(await m2.send(SecretChange("device.forget", ["device": id], reason: "r")) == .done)
    #expect(signer.forgot && !m2.enrolled)
  }
}
