import Foundation
import Testing
@testable import SuslikKit

/// Connections ▸ WhatsApp's phones: `phones` read as the contract says (docs/API.md, jagajaga/suslik #19), hidden from a
/// server older than them, the bodies of `POST …/whatsapp/phone` and of another phone's sign-in, the model against the
/// demo server, and a phone's key named by its last four digits only. feature: connect.whatsapp
@MainActor @Suite struct WhatsAppPhonesTests {
  static let answer = #"""
  {"connections":[{"id":"whatsapp","title":"WhatsApp","kind":"signin","state":"connected","detail":"","needs":[],"accounts":[],
    "phones":[
      {"number":"447700900123","last4":"0123","first":true,"email":"alex@example.com","ownEmail":false,"signedIn":true,"business":false,
       "key":"WHATSAPP_DECRYPTION_KEY","keySet":true,"ownKey":false},
      {"number":"447700900456","last4":"0456","first":false,"email":"shop@example.com","ownEmail":true,"signedIn":false,"business":true,
       "key":"WHATSAPP_DECRYPTION_KEY_447700900456","keySet":true,"ownKey":true},
      {"number":"12","last4":"12","first":false},
      {"number":"447700900789","key":"SOMETHING_ELSE"}
    ]},
    {"id":"telegram","title":"Telegram account","kind":"signin","state":"ready","detail":"","needs":[]}]}
  """#

  @Test func phonesAreReadAsTheContractSays() throws {
    let c = try Connections.parse(Data(Self.answer.utf8))
    let phones = try #require(c["whatsapp"]?.phones)
    #expect(phones.map(\.last4) == ["0123", "0456", "0789"], "a number that is not 7 to 15 digits is left out")
    #expect(phones[0].first && phones[0].signedIn && !phones[0].ownEmail && phones[0].key == "WHATSAPP_DECRYPTION_KEY")
    #expect(!phones[1].first && phones[1].ownEmail && phones[1].business && phones[1].keySet && phones[1].ownKey)
    #expect(phones[1].email == "shop@example.com" && phones[1].key == "WHATSAPP_DECRYPTION_KEY_447700900456")
    #expect(phones[2].key == "" && !phones[2].keySet && !phones[2].signedIn, "a key that is not a WhatsApp backup key is never opened")
    #expect(c["telegram"]?.phones == nil)
  }

  @Test func anOlderServerHasNoPhones() throws {
    let old = #"{"connections":[{"id":"whatsapp","title":"WhatsApp","kind":"signin","state":"ready","detail":"","needs":[]}]}"#
    #expect(try Connections.parse(Data(old.utf8))["whatsapp"]?.phones == nil, "no section")
    let none = #"{"connections":[{"id":"whatsapp","kind":"signin","state":"ready","phones":[]}]}"#
    #expect(try Connections.parse(Data(none.utf8))["whatsapp"]?.phones == [])
  }

  @Test func theBodiesSayOnlyWhatChanged() throws {
    func json(_ o: [String: Any]) throws -> String {
      String(decoding: try JSONSerialization.data(withJSONObject: o, options: .sortedKeys), as: UTF8.self)
    }
    #expect(try json(WhatsAppPhone.settingsBody(number: "447700900456", business: true)) == #"{"business":true,"number":"447700900456"}"#)
    #expect(try json(WhatsAppPhone.settingsBody(number: "447700900456", email: " shop@example.com ")) == #"{"email":"shop@example.com","number":"447700900456"}"#)
    #expect(try json(WhatsAppPhone.settingsBody(number: "447700900456", email: "")) == #"{"email":"","number":"447700900456"}"#,
            "\"\" is the main phone's account")
    #expect(WhatsAppPhone.signInBody(number: "447700900456") == ["number": "447700900456"])
    #expect(WhatsAppPhone.signInBody(number: "447700900456", email: "shop@example.com") == ["number": "447700900456", "email": "shop@example.com"])
    #expect(WhatsAppPhone.signInBody(number: "447700900456", email: " ") == ["number": "447700900456"])
  }

  @Test func aPhoneKeyIsNamedByItsLastFourDigits() {
    #expect(KeyNames.name(key: "WHATSAPP_DECRYPTION_KEY_447700900456") == "WhatsApp backup key (+0456)")
    #expect(KeyNames.words(in: "Set WHATSAPP_DECRYPTION_KEY_447700900456 first") == "Set WhatsApp backup key (+0456) first")
    #expect(!KeyNames.name(key: "WHATSAPP_DECRYPTION_KEY_447700900456").contains("900456"), "never the full number")
  }

  // MARK: against the demo server

  static func model() async -> (ConnectionsModel, RecordingBackend) {
    let rec = RecordingBackend(DemoBackend(wordDelay: 0))
    let m = ConnectionsModel(backend: rec, fast: 0.02, slow: 0.05)
    await m.load()
    return (m, rec)
  }

  @Test func theDemoListsThreePhones() async throws {
    let (m, _) = await Self.model()
    let p = try #require(m["whatsapp"]?.phones)
    #expect(p.map(\.last4) == ["0123", "0456", "0789"] && p[0].first && !p[1].first)
    #expect(p[1].ownEmail && p[1].signedIn && p[1].business && p[1].ownKey && p[1].keySet)
    #expect(!p[2].ownEmail && p[2].email == p[0].email && !p[2].keySet)
  }

  @Test func theBusinessSwitchAndTheAccountAreSent() async throws {
    let (m, rec) = await Self.model()
    await m.setPhone("447700900789", business: true)
    #expect(m["whatsapp"]?.phones?[2].business == true && m.errors.isEmpty)
    #expect(rec.calls.contains { $0.hasPrefix("POST api/v1/connect/whatsapp/phone ") && $0.contains("\"business\":true") })
    await m.setPhone("447700900789", email: "other@example.com")
    #expect(m["whatsapp"]?.phones?[2].email == "other@example.com" && m["whatsapp"]?.phones?[2].ownEmail == true)
    await m.setPhone("447700900789", email: "")
    #expect(m["whatsapp"]?.phones?[2].ownEmail == false && m["whatsapp"]?.phones?[2].email == "alex@example.com", "back to the main phone's")
  }

  @Test func aRefusalPutsTheSwitchBack() async throws {
    let (m, _) = await Self.model()
    await m.setPhone("447700900999", business: true)
    #expect(m.errors[ConnectionsModel.phoneKey("447700900999")] != nil)
    #expect(m["whatsapp"]?.phones?.allSatisfy { $0.number != "447700900999" } == true)
    await m.setPhone("447700900789", email: "not an address")
    #expect(m.errors[ConnectionsModel.phoneKey("447700900789")] != nil && m["whatsapp"]?.phones?[2].ownEmail == false)
  }

  @Test func anotherPhoneSignsInThroughGooglesPage() async throws {
    let rec = RecordingBackend(DemoBackend(wordDelay: 0))
    let m = ConnectionsModel(backend: rec, fast: 0.02, slow: 0.05)
    let f = HistoryImportFlow(connections: m, secrets: SecretsModel(backend: rec, signer: TestSigner()), phone: "447700900456",
                              demoSetUpCode: DemoSecrets.code)
    #expect(f.only == .whatsapp)
    await f.load()
    #expect(f.step == .whatsappGoogle && f.googlePage == WhatsAppSignIn.setupURL && f.screens == [.whatsappGoogle])
    let start = try #require(rec.calls.first { $0.hasPrefix("POST api/v1/connect/whatsapp/login ") })
    #expect(start.contains("\"number\":\"447700900456\"") && !start.contains("numbers"))
    f.googleToken("demo-token")
    try await untilOrStop("signed in") { f.step == .importing }
    #expect(m["whatsapp"]?.phones?[1].signedIn == true)
    #expect(m["whatsapp"]?.state == .needsKeys, "the connection itself is the main phone's")
  }

  @Test func aPhoneWithoutItsKeyIsRefusedByName() async throws {
    let rec = RecordingBackend(DemoBackend(wordDelay: 0))
    let m = ConnectionsModel(backend: rec, fast: 0.02, slow: 0.05)
    let f = HistoryImportFlow(connections: m, secrets: SecretsModel(backend: rec, signer: TestSigner()), phone: "447700900789")
    await f.load()
    #expect(f.step == .whatsappGoogle && f.googlePage == nil)
    let e = try #require(m.errors["whatsapp"])
    #expect(e.contains("WhatsApp backup key (+0789)") && !KeyNames.hasVariable(e))
  }
}
