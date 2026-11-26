import AppKit
import CryptoKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// A software key for the pictures (the app's MacKey would reach the Keychain and the Secure Enclave).
final class PictureSigner: SecretsSigner, @unchecked Sendable {
  let key = P256.Signing.PrivateKey()
  func publicKey() async -> String? { SecretsOps.spki(x963: key.publicKey.x963Representation)?.base64EncodedString() }
  func ensureKey() async throws -> String { await publicKey()! }
  func sign(_ payload: String, reason: String) async throws -> String? { try key.signature(for: Data(payload.utf8)).derRepresentation.base64EncodedString() }
  func forget() async {}
}

/// The answers of a real server, read from files (`live.json`, `live_payments.json`, `live_selfadmin.json`).
final class FileSecrets: SectionsBackend, @unchecked Sendable {
  let dir: String
  init(dir: String) { self.dir = dir }
  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    let name = switch path { case "api/v1/secrets": "live"; case "api/v1/secrets/payments": "live_payments"; case "api/v1/secrets/selfadmin": "live_selfadmin"; default: "" }
    guard method == "GET", !name.isEmpty else { throw GatewayError(status: 404, message: "Not here") }
    return try Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(name).json"))
  }
}

/// Settings ▸ Secrets drawn offscreen, every page at the window's narrowest and a wider size, light and dark:
/// `SUSLIK_SNAPSHOTS=DIR swift test --filter SecretsSnapshotTests` (and SUSLIK_SECRETS_LIVE=DIR for a server's answers).
/// Without the variable it still draws each page once and checks that its words are drawn at all.
@MainActor @Suite struct SecretsSnapshotTests {
  static func demoModel(enrolled: Bool) async -> SecretsModel {
    let model = SecretsModel(backend: DemoBackend(wordDelay: 0), signer: PictureSigner(), pollEvery: 0.05, pollFor: 0.2)
    await model.load()
    if enrolled { _ = await model.enroll(code: DemoSecrets.code, name: "Mac · Alex's MacBook Pro", reason: "") }
    return model
  }

  @Test func pagesDrawTheirWords() async throws {
    let model = await Self.demoModel(enrolled: true)
    model.dismissStatus()
    for page in SecretsPage.allCases {
      let rep = try #require(await Offscreen.draw(SecretsSettings(model: model, page: page), size: NSSize(width: 640, height: 640), settle: 0.8))
      // The segmented control at the top, and the first section's rows below it.
      #expect(Offscreen.ink(rep, in: CGRect(x: 120, y: 10, width: 400, height: 30)) > 0.02, "\(page): the page picker")
      #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 60, width: 580, height: 200)) > 0.01, "\(page): its rows")
    }
  }

  @Test func pictures() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let fresh = await Self.demoModel(enrolled: false)
    let model = await Self.demoModel(enrolled: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [640, 960] as [CGFloat] {
        for page in SecretsPage.allCases {
          try Offscreen.write(await Offscreen.draw(SecretsSettings(model: model, page: page), size: NSSize(width: width, height: 900), look: look, settle: 0.8),
                              "\(dir)/secrets-\(page.rawValue)-\(Int(width))-\(name).png")
        }
        try Offscreen.write(await Offscreen.draw(SecretsSettings(model: fresh, page: .keys), size: NSSize(width: width, height: 640), look: look, settle: 0.8),
                            "\(dir)/secrets-keys-not-set-up-\(Int(width))-\(name).png")
      }
      // A change in flight: the bar with the server's words and the apply.
      _ = await model.send(.setSecret("TEST_DUMMY_KEY", value: "dummy-1234", reason: ""))
      try Offscreen.write(await Offscreen.draw(SecretsSettings(model: model, page: .keys), size: NSSize(width: 640, height: 640), look: look, settle: 0.1),
                          "\(dir)/secrets-bar-\(name).png")
      let k = try #require(model.overview?.key("SLACK_USER_TOKEN_ACME"))
      let sa = try #require(model.selfAdmin?.pending)
      let sheets: [(String, AnyView, NSSize)] = [
        ("setkey", AnyView(SetKeySheet(secret: k, model: model, close: {})), NSSize(width: 460, height: 300)),
        ("setup", AnyView(SetUpMacSheet(model: fresh, close: {})), NSSize(width: 460, height: 260)),
        ("card", AnyView(CardSheet(model: model, close: {})), NSSize(width: 520, height: 440)),
        ("slack", AnyView(AddSlackSheet(model: model, close: {})), NSSize(width: 460, height: 420)),
        ("diff", AnyView(DiffSheet(pending: sa[0], model: model, close: {})), NSSize(width: 760, height: 580)),
        ("shot", AnyView(ShotSheet(pending: sa[1], model: model, close: {})), NSSize(width: 760, height: 600)),
      ]
      for (n, v, size) in sheets {
        try Offscreen.write(await Offscreen.draw(v, size: size, look: look, settle: 0.8), "\(dir)/sheet-\(n)-\(name).png")
      }
    }
    // A real server's answers (no values are in them), drawn the same way.
    if let live = ProcessInfo.processInfo.environment["SUSLIK_SECRETS_LIVE"] {
      let m = SecretsModel(backend: FileSecrets(dir: live), signer: PictureSigner())
      await m.load()
      #expect(m.overview != nil, "the live overview reads")
      for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        for width in [640, 960] as [CGFloat] {
          for page in SecretsPage.allCases {
            try Offscreen.write(await Offscreen.draw(SecretsSettings(model: m, page: page), size: NSSize(width: width, height: 1400), look: look, settle: 0.8),
                                "\(dir)/live-\(page.rawValue)-\(Int(width))-\(name).png")
          }
        }
      }
    }
  }
}
