import Foundation
import Testing
@testable import SuslikKit

/// The Google page's accesses (feature: connect.google_setup): `drive` read from the server, each access's state,
/// what Add and Remove send (a link with the new set; Drive's own sign-in and Remove), the last part refused, and the
/// demo answering both.
@MainActor @Suite(.serialized) struct GoogleAccessTests {
  static func setup(_ accounts: String) throws -> GoogleSetup {
    try GoogleSetup.parse(Data(#"{"done":{},"accounts":[\#(accounts)]}"#.utf8))
  }

  @Test func readsDrive() throws {
    let s = try Self.setup(#"""
      {"label":"a","email":"a@example.com","parts":["gmail"],"drive":"full"},
      {"label":"b","email":"","parts":["calendar"],"drive":"read"},
      {"label":"c","email":"","parts":["contacts"],"drive":null},
      {"label":"d","email":"","parts":["contacts"]},
      {"label":"e","email":"","parts":null,"drive":"bogus"}
      """#)
    #expect(s.accounts.map(\.drive) == [.full, .read, nil, nil, nil])
    #expect(s.accounts[4].parts == nil)
  }

  @Test func eachAccessHasItsState() {
    let a = GoogleSetup.Account(label: "a", email: "", parts: [.gmail, .contacts], actions: true, drive: .read)
    #expect(GoogleAccess.allCases.map { GoogleAccess.state($0, of: a) } == [.off, .on, .on, .on, .off, .readOnly])
    let full = GoogleSetup.Account(label: "f", email: "", parts: [.calendar], drive: .full)
    #expect(GoogleAccess.allCases.map { GoogleAccess.state($0, of: full) } == [.on, .off, .off, .off, .off, .on])
    let unknown = GoogleSetup.Account(label: "u", email: "", parts: nil, drive: nil)
    #expect(GoogleAccess.allCases.map { GoogleAccess.state($0, of: unknown) } == [nil, nil, nil, nil, nil, .off], "only Drive is known")
  }

  @Test func addAndRemoveLinkWithTheNewSet() throws {
    let a = GoogleSetup.Account(label: "work", email: "", parts: [.gmail, .contacts], actions: false, triage: true, drive: .full)
    let addCal = try #require(GoogleAccess.linkBody(.calendar, on: true, for: a)).json
    #expect(addCal["label"] as? String == "work" && addCal["via"] as? String == "server")
    #expect(addCal["parts"] as? [String] == ["gmail", "calendar", "contacts"] && addCal["actions"] as? Bool == false && addCal["triage"] as? Bool == true)
    #expect(addCal["drive"] == nil, "the server keeps full Drive unless told drive: false")
    let noGmail = try #require(GoogleAccess.linkBody(.gmail, on: false, for: a)).json
    #expect(noGmail["parts"] as? [String] == ["contacts"] && noGmail["triage"] as? Bool == false, "archiving goes with Gmail")
    let drafts = try #require(GoogleAccess.linkBody(.drafts, on: true, for: a)).json
    #expect(drafts["parts"] as? [String] == ["gmail", "contacts"] && drafts["actions"] as? Bool == true)
    #expect(GoogleAccess.linkBody(.drafts, on: false, for: a)?.actions == false)
    #expect(GoogleAccess.linkBody(.drive, on: true, for: a) == nil, "Drive has its own sign-in")
    #expect(GoogleAccess.linkBody(.gmail, on: true, for: GoogleSetup.Account(label: "u", email: "")) == nil, "unknown parts: link again first")
    let one = GoogleSetup.Account(label: "o", email: "", parts: [.calendar])
    #expect(GoogleAccess.refusal(removing: .calendar, from: one) == .lastPart && GoogleAccess.linkBody(.calendar, on: false, for: one) == nil)
    #expect(GoogleAccess.refusal(removing: .drafts, from: one) == nil && GoogleAccess.refusal(removing: .drive, from: one) == nil)
    #expect(GoogleLinkBody(label: "x", drive: false).json["drive"] as? Bool == false)
  }

  static func flow(drive: [String: String] = [:], parts: [String: [String]] = [:]) async -> (GoogleSetupFlow, RecordingBackend, GoogleSetupTests.Opened) {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoGoogleSetup(fresh: false, path: "external", accounts: ["personal", "work"], drive: drive, parts: parts)
    let rec = RecordingBackend(demo)
    let m = ConnectionsModel(backend: rec, fast: 0.02, slow: 0.05)
    let opened = GoogleSetupTests.Opened()
    let f = GoogleSetupFlow(connections: m, secrets: SecretsModel(backend: rec, signer: TestSigner(), pollEvery: 0.02, pollFor: 0.2), start: .link,
                            demoSetUpCode: DemoSecrets.code, callTimeout: 2, linkTimeout: 5) { opened.urls.append($0) }
    await f.load()
    return (f, rec, opened)
  }

  func account(_ f: GoogleSetupFlow, _ label: String) -> GoogleSetup.Account? { f.setup?.accounts.first { $0.label == label } }

  @Test func removingAPartLinksAgainWithoutIt() async throws {
    let (f, rec, opened) = await Self.flow(drive: ["work": "full"])
    #expect(f.step == .link && f.canChangeAccess)
    await f.change(.contacts, on: false, account: "work")
    await until("the work account's parts changed") { !f.linkRunning && account(f, "work")?.parts == [.gmail, .calendar] }
    let start = try #require(rec.calls.first { $0.hasPrefix("POST api/v1/connect/google/login") })
    #expect(start.contains(#""label":"work""#) && start.contains(#""parts":["gmail","calendar"]"#) && !start.contains("drive"))
    #expect(opened.urls.count == 1, "Google's page opened once")
    #expect(account(f, "work")?.drive == .full, "Drive stays")
    #expect(account(f, "personal")?.parts == [.gmail, .calendar, .contacts], "the other account is untouched")
  }

  @Test func theLastPartStaysAndSaysWhy() async {
    let (f, rec, opened) = await Self.flow(parts: ["work": ["calendar"]])
    await f.change(.calendar, on: false, account: "work")
    #expect(f.problem == .lastPart(.calendar))
    #expect(!rec.calls.contains { $0.hasPrefix("POST api/v1/connect/google/login") } && opened.urls.isEmpty)
  }

  @Test func driveHasItsOwnSignInAndRemove() async {
    let (f, rec, opened) = await Self.flow()
    #expect(account(f, "work")?.drive == nil)
    await f.change(.drive, on: true, account: "work")
    #expect(rec.calls.contains { $0.hasPrefix("POST api/v1/connect/more/google-drive/oauth") })
    #expect(opened.urls.first?.host() == "accounts.google.com")
    #expect(account(f, "work")?.drive == .full && account(f, "personal")?.drive == nil, "the demo grants it to the account asked")
    await f.change(.drive, on: false, account: "work")
    #expect(rec.calls.contains { $0.hasPrefix("DELETE api/v1/connect/more/google-drive") })
    #expect(account(f, "work")?.drive == nil && f.connections.errors[f.driveKey] == nil)
  }

  @Test func newAccountsStartWithEveryPermissionAndNeverInheritAnEdit() async throws {
    let (f, rec, _) = await Self.flow(drive: ["work": "read"], parts: ["work": ["calendar"]])
    f.relink("work")
    #expect(f.parts == [.calendar] && !f.triage && !f.actions)
    f.link()
    await until("the existing account linked") { !f.working && !f.linkRunning && f.relinking == nil }
    let old = try #require(rec.calls.first { $0.hasPrefix("POST api/v1/connect/google/login") })
    #expect(!old.contains("drive") && account(f, "work")?.drive == .read)
    f.drive = false
    f.linkAnother()
    #expect(f.parts == Set(GoogleSetup.Part.allCases) && f.triage && f.actions && f.drive)
    let label = f.label
    f.link()
    await until("the new account linked") { self.account(f, label) != nil }
    let start = try #require(rec.calls.last { $0.hasPrefix("POST api/v1/connect/google/login") })
    #expect(start.contains(#""triage":true"#) && start.contains(#""actions":true"#) && start.contains(#""drive":true"#))
    let added = try #require(account(f, label))
    #expect(added.drive == .full && added.actions && added.triage && added.parts == [.gmail, .calendar, .contacts])
    await f.change(.triage, on: false, account: label)
    await until("mail archiving turned off") { self.account(f, label)?.triage == false }
    #expect(account(f, label)?.drive == .full && account(f, label)?.actions == true)
    #expect(account(f, "work")?.drive == .read)
  }

  @Test func newAccountCanDeclineDriveWithoutLosingMailPermissions() async throws {
    let (f, rec, _) = await Self.flow()
    f.linkAnother()
    f.drive = false
    let label = f.label
    f.link()
    await until("the new account linked") { self.account(f, label) != nil }
    let body = try #require(rec.calls.last { $0.hasPrefix("POST api/v1/connect/google/login") })
    #expect(body.contains(#""drive":false"#))
    let added = try #require(account(f, label))
    #expect(added.drive == nil && added.actions && added.triage)
  }

  @Test func individualPermissionsRemainIndependent() throws {
    let a = GoogleSetup.Account(label: "work", email: "", parts: [.gmail, .calendar, .contacts], actions: true, triage: true, drive: .full)
    for x in [GoogleAccess.triage, .drafts, .calendar, .contacts, .gmail] {
      let body = try #require(GoogleAccess.linkBody(x, on: false, for: a))
      #expect(body.drive == nil)
      #expect(body.actions == (x != .drafts))
      #expect(body.triage == (x != .triage && x != .gmail))
      #expect(body.parts == GoogleSetup.Part.allCases.filter { $0 != x.part })
    }
    let contacts = GoogleSetup.Account(label: "home", email: "", parts: [.contacts])
    #expect(GoogleAccess.linkBody(.triage, on: true, for: contacts) == nil)
    #expect(GoogleAccess.linkBody(.drafts, on: true, for: contacts) == nil)
  }
}
