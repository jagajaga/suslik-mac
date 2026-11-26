import Foundation
import Testing
@testable import SuslikKit

/// A backend that passes every call to the demo and records each one ("POST api/v1/connect/telegram/login {}").
final class RecordingBackend: SectionsBackend, @unchecked Sendable {
  let demo: DemoBackend
  private let lock = NSLock()
  private var list: [String] = []
  init(_ demo: DemoBackend) { self.demo = demo }
  var calls: [String] { lock.withLock { list } }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    let b = body.map { String(decoding: $0, as: UTF8.self) } ?? ""
    lock.withLock { list.append("\(method) \(path) \(b)") }
    return try await demo.sectionsData(method, path, query: query, body: body)
  }
}

/// "Import my history" against the demo server: the clicks and screens from Import My History to "importing" are
/// pinned for each source, so the way cannot quietly grow; what is pre-selected; the key's paste; this Mac's set-up;
/// and no phone number or login code is ever sent. feature: connect.list
@MainActor @Suite struct HistoryImportTests {
  /// The counts this flow is held to (demo mode, a Mac set up for signed changes, an account without a cloud password).
  /// Telegram: Import My History, tick Telegram, Continue; then he scans the code on his phone (or opens the link in
  /// Telegram on this Mac: one click more). WhatsApp: Import My History, tick WhatsApp, Continue, Paste (the key, signed
  /// with Touch ID), Continue (after typing his number); then Google's own page.
  static let telegramClicks = 3
  static let telegramScreens: [HistoryImportFlow.Step] = [.choose, .telegram, .importing]
  static let whatsAppClicks = 5
  static let whatsAppScreens: [HistoryImportFlow.Step] = [.choose, .whatsappKey, .whatsappAccount, .whatsappGoogle, .importing]

  static let key = String(repeating: "0123456789", count: 6) + "0123"
  /// As WhatsApp shows it: groups of four, a line each sixteen digits.
  static var pastedKey: String {
    let groups = stride(from: 0, to: 64, by: 4).map { String(Array(key)[$0..<$0 + 4]) }
    return stride(from: 0, to: 16, by: 4).map { groups[$0..<$0 + 4].joined(separator: " ") }.joined(separator: "\n")
  }

  static func flow(only: HistorySource? = nil, enrolled: Bool = true) async -> (HistoryImportFlow, DemoBackend, RecordingBackend) {
    let demo = DemoBackend(wordDelay: 0)
    let rec = RecordingBackend(demo)
    let m = ConnectionsModel(backend: rec, fast: 0.02, slow: 0.05)
    let f = HistoryImportFlow(connections: m, secrets: SecretsModel(backend: rec, signer: TestSigner(), pollEvery: 0.02, pollFor: 0.2),
                              only: only, demoSetUpCode: enrolled ? DemoSecrets.code : nil)
    await f.load()
    return (f, demo, rec)
  }

  static func until(_ what: () -> Bool) async {
    for _ in 0..<300 where !what() { try? await Task.sleep(nanoseconds: 20_000_000) }
  }

  @Test func telegramIsThreeClicksToImporting() async throws {
    let (f, _, rec) = await Self.flow()
    #expect(f.step == .choose && f.chosen.isEmpty, "nothing signed in yet: nothing ticked")
    #expect(!f.canContinue)
    f.toggle(.telegram)
    f.next()
    #expect(f.step == .telegram)
    // The demo's phone scans the code a few looks after it shows; the import starts by itself.
    await Self.until { f.step == .importing }
    #expect(f.step == .importing)
    #expect(f.history(.telegram)?.state == .importing)
    #expect(f.clicks == Self.telegramClicks, "clicks: \(f.clicks)")
    #expect(f.screens == Self.telegramScreens, "screens: \(f.screens)")
    // What went to the server for Telegram: the sign-in with nothing in it, never a phone number or a login code.
    let telegram = rec.calls.filter { $0.hasPrefix("POST api/v1/connect/telegram") }
    #expect(telegram == ["POST api/v1/connect/telegram/login {}"], "\(telegram)")
    #expect(!rec.calls.contains { $0.contains("phone") || $0.contains("telegram/code") || $0.contains("method") })
  }

  @Test func whatsAppIsFiveClicksToImporting() async throws {
    let (f, _, rec) = await Self.flow()
    f.toggle(.whatsapp)
    f.next()
    #expect(f.step == .whatsappKey, "the key first: the server needs it")
    await f.pasteKey(Self.pastedKey)
    #expect(f.step == .whatsappAccount, "pasted, signed and set: on to the account")
    #expect(f.email == "alex@example.com", "filled in from the linked Google account")
    f.numbers = "+44 7700 900123"
    await f.continueAccount()
    #expect(f.step == .whatsappGoogle && f.googlePage?.host() == "accounts.google.com")
    #expect(f.googlePage == WhatsAppSignIn.setupURL, "Google's Android sign-in, not the Gmail consent page")
    f.googleToken("demo-demo-demo")
    await Self.until { f.step == .importing }
    #expect(f.step == .importing && f.history(.whatsapp)?.state == .importing)
    #expect(f.clicks == Self.whatsAppClicks, "clicks: \(f.clicks)")
    #expect(f.screens == Self.whatsAppScreens, "screens: \(f.screens)")
    // The key went through the signed Secrets change, as its 64 digits; the sign-in took the email and number only.
    // (The demo's Mac is set up first, with its authenticator code: device.enroll.)
    let change = try #require(rec.calls.first { $0.hasPrefix("POST api/v1/secrets/changes") && $0.contains("secret.set") })
    #expect(change.contains("WHATSAPP_DECRYPTION_KEY") && change.contains(Self.key) && change.contains("\"sig\""))
    let login = try #require(rec.calls.first { $0.hasPrefix("POST api/v1/connect/whatsapp/login") })
    #expect(login.contains("\"email\":\"alex@example.com\"") && login.contains("\"numbers\":\"447700900123\""))
    #expect(!rec.calls.contains { $0.contains("google/code") }, "not the Gmail sign-in")
  }

  /// Both at once: Telegram first, then WhatsApp; the counts are the two flows' without their repeated choice.
  @Test func bothInOneGo() async throws {
    let (f, _, _) = await Self.flow()
    f.toggle(.telegram); f.toggle(.whatsapp)
    f.next()
    #expect(f.step == .telegram)
    await Self.until { f.step == .whatsappKey }
    #expect(f.step == .whatsappKey)
    await f.pasteKey(Self.pastedKey)
    f.numbers = "447700900123"
    await f.continueAccount()
    f.googleToken("demo-demo-demo")
    await Self.until { f.step == .importing }
    #expect(f.history(.telegram)?.state == .importing && f.history(.whatsapp)?.state == .importing)
    #expect(f.clicks == 6 && f.screens == [.choose, .telegram, .whatsappKey, .whatsappAccount, .whatsappGoogle, .importing], "\(f.clicks) \(f.screens)")
  }

  /// A source signed in already is ticked, cannot be unticked, and Continue goes straight to what it imports.
  @Test func signedInSourcesArePreselected() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.showConnectHistory("telegram", "importing")
    let m = ConnectionsModel(backend: demo, fast: 0.02, slow: 0.05)
    let f = HistoryImportFlow(connections: m, secrets: SecretsModel(backend: demo, signer: TestSigner()))
    await f.load()
    #expect(f.chosen == [.telegram] && f.signedIn(.telegram) && !f.signedIn(.whatsapp))
    f.toggle(.telegram)
    #expect(f.chosen == [.telegram] && f.clicks == 1, "a signed-in source stays ticked; the click is not taken")
    f.next()
    #expect(f.step == .importing && f.screens == [.choose, .importing])
  }

  /// A connection's own row opens on its source: no choice, the sign-in at once.
  @Test func aRowOpensOnItsSource() async throws {
    let (f, _, _) = await Self.flow(only: .telegram)
    #expect(f.step == .telegram && f.screens == [.telegram] && f.chosen == [.telegram])
    await Self.until { f.step == .importing }
    #expect(f.step == .importing)
  }

  /// The cloud password, when the account has one: one input on the same screen, one click more.
  @Test func theCloudPasswordIsTheOneInput() async throws {
    let (f, demo, rec) = await Self.flow()
    await demo.demoTelegramTwoStep(true)
    f.toggle(.telegram); f.next()
    await Self.until { f.connections.login("telegram")?.state == .password }
    #expect(f.step == .telegram && f.connections.login("telegram")?.message == "Your Telegram account has a cloud password. Enter it here to finish signing in.")
    let entry = SecretEntry()
    entry.value = "correct horse"
    await f.sendPassword(entry)
    #expect(entry.value.isEmpty, "the field is emptied once it was sent")
    await Self.until { f.step == .importing }
    #expect(f.clicks == Self.telegramClicks + 1 && f.screens == Self.telegramScreens)
    #expect(rec.calls.contains("POST api/v1/connect/telegram/password {\"password\":\"correct horse\"}"))
  }

  /// A paste that is not the key says why and stays; nothing is sent.
  @Test func aWrongPasteSaysWhy() async throws {
    let (f, _, rec) = await Self.flow(only: .whatsapp)
    #expect(f.step == .whatsappKey)
    await f.pasteKey(String(Self.key.dropLast()))
    #expect(f.problem == .digits(63) && f.step == .whatsappKey)
    await f.pasteKey("my key is " + Self.key)
    #expect(f.problem == .notAKey)
    await f.pasteKey(nil)
    #expect(f.problem == .nothingPasted)
    #expect(!rec.calls.contains { $0.contains("secrets/changes") })
  }

  /// A Mac not set up for signed changes: its authenticator code once, then the pasted key is set without pasting again.
  @Test func aMacNotSetUpIsSetUpOnce() async throws {
    let (f, _, _) = await Self.flow(only: .whatsapp, enrolled: false)
    await f.pasteKey(Self.pastedKey)
    #expect(f.step == .setUpMac)
    await f.setUpMac(code: "000000", name: "Mac · test")
    #expect(f.step == .setUpMac && f.problem != nil, "a wrong code says so")
    await f.setUpMac(code: DemoSecrets.code, name: "Mac · test")
    #expect(f.step == .whatsappAccount, "set up, then the key it was given")
    #expect(f.connections["whatsapp"]?.needs.isEmpty == true)
  }

  /// The key's set already: WhatsApp starts at the account.
  @Test func aKeySetAlreadyIsNotAskedFor() async throws {
    let (f, demo, _) = await Self.flow()
    _ = demo
    await f.pasteKeyForTest()
    #expect(f.connections["whatsapp"]?.needs.isEmpty == true)
    let again = HistoryImportFlow(connections: f.connections, secrets: f.secrets, only: .whatsapp)
    await again.load()
    #expect(again.step == .whatsappAccount && again.screens == [.whatsappAccount])
  }
}

extension HistoryImportFlow {
  /// Sets the demo's WhatsApp key the way the flow does (for a test that needs it set).
  func pasteKeyForTest() async {
    toggle(.whatsapp); next()
    await pasteKey(HistoryImportTests.pastedKey)
  }
}
