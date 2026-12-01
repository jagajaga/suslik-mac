import Foundation
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// suslik://settings/secrets-<page> opens that page of Secrets in both apps (the Mac's tab, the iPhone's list), and the
/// iPhone's list says each page's state in a few words. feature: settings.secrets
@MainActor @Suite struct SecretsLinkTests {
  @Test func aLinkNamesItsPage() {
    #expect(SecretsPage(link: "secrets-payments") == .payments)
    #expect(SecretsPage(link: "Secrets-Google") == .google)
    #expect(SecretsPage(link: "secrets-slack") == .slack)
    #expect(SecretsPage(link: "secrets-requests") == .approvals)
    #expect(SecretsPage(link: "secrets-selfadmin") == .approvals)
    #expect(SecretsPage(link: "secrets-key-OPENAI_API_KEY") == .keys, "a key's link is on API Keys")
    #expect(SecretsPage(link: "secrets") == nil, "the pane itself")
    #expect(SecretsPage(link: "secure") == nil)
    #expect(SecretsPage(link: "secrets-nonsense") == nil)
    #expect(SecretsPage(link: "connections") == nil)
  }

  @Test func theListSaysEachPagesState() async {
    let model = SecretsModel(backend: DemoBackend(wordDelay: 0), signer: PictureSigner(), pollEvery: 0.05, pollFor: 0.2)
    #expect(SecretsPage.keys.summary(model) == "", "nothing before the keys are read")
    await model.load()
    let o = try! #require(model.overview)
    let missing = o.apiKeys.filter { $0.required && !$0.set }.count
    #expect(SecretsPage.keys.summary(model) == (missing > 0 ? "\(missing) required not set" : "All set"))
    #expect(SecretsPage.payments.summary(model) == (model.payments!.enabled ? "On" : "Off"))
    #expect(SecretsPage.google.summary(model).hasSuffix("linked") || SecretsPage.google.summary(model) == "None")
  }

  /// The Mac's router hands a key to the shared pane through SecretsFocus, which the pane clears once it opened it.
  @Test func theMacRouterFillsTheSharedFocus() {
    SettingsRouter.shared.secretKey = "OPENAI_API_KEY"
    #expect(SecretsFocus.shared.key == "OPENAI_API_KEY")
    SecretsFocus.shared.key = nil
    #expect(SettingsRouter.shared.secretKey == nil)
  }
}
