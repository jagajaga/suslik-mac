import Foundation
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// Settings ▸ Secrets ▸ API Keys lists under Required exactly the keys the server marks `required` (from its AI
/// provider and the modules switched on), and the rest under Optional: the app decides nothing about it.
/// feature: secrets.keys
@MainActor @Suite struct SecretsRequiredTests {
  static func required(_ o: SecretsOverview) -> [String] {
    SecretsKeysPage.groups(o.apiKeys).first { $0.0 == String(localized: "Required") }?.1.map(\.key) ?? []
  }

  static func optional(_ o: SecretsOverview) -> [String] {
    SecretsKeysPage.groups(o.apiKeys).first { $0.0 == String(localized: "Optional") }?.1.map(\.key) ?? []
  }

  @Test func requiredIsWhatTheServerMarks() throws {
    // Whatever the keys are: a bot token or an Anthropic key the server does not mark is optional; an unusual one it
    // marks is required.
    let o = try SecretsOverview.parse(Data(#"""
      {"thisDevice":{"id":1},"secrets":[
        {"key":"TELEGRAM_BOT_TOKEN","required":false,"kind":"secret"},
        {"key":"ANTHROPIC_API_KEY","required":false,"kind":"secret"},
        {"key":"OPENAI_API_KEY","kind":"secret"},
        {"key":"SOME_MODULE_KEY","required":true,"kind":"secret"}]}
      """#.utf8))
    #expect(Self.required(o) == ["SOME_MODULE_KEY"])
    #expect(Self.optional(o) == ["TELEGRAM_BOT_TOKEN", "ANTHROPIC_API_KEY", "OPENAI_API_KEY"])
  }

  @Test func theDemoServersMarkByProviderAndModules() async throws {
    let demo = DemoBackend(wordDelay: 0)
    // The full demo runs on an Anthropic API key: that key alone is required.
    let full = try await demo.secretsOverview()
    #expect(Self.required(full) == ["ANTHROPIC_API_KEY"])
    #expect(Self.optional(full).contains("TELEGRAM_BOT_TOKEN"))
    // The set-up one runs on a Claude subscription: only the modules' keys (Gmail's OAuth client while Gmail is on).
    await demo.demoSecretsOnlyKeys(true)
    let sub = try await demo.secretsOverview()
    #expect(Set(Self.required(sub)) == ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"])
    #expect(!Self.required(sub).contains("ANTHROPIC_API_KEY") && !Self.required(sub).contains("TELEGRAM_BOT_TOKEN"))
    // Meeting notes switched on: its keys become required.
    await demo.showConnectModule("meetings", on: true)
    let meetings = try await demo.secretsOverview()
    #expect(Set(Self.required(meetings)) == ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET", "ELEVENLABS_API_KEY", "ANTHROPIC_API_KEY"])
    // Each list's Required is the server's own marks, nothing more or less.
    for o in [full, sub, meetings] { #expect(Self.required(o) == o.apiKeys.filter(\.required).map(\.key)) }
  }
}
