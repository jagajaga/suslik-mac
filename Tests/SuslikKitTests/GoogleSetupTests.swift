import Foundation
import Synchronization
import Testing
@testable import SuslikKit

/// The guided Google setup (docs/API.md "Google setup"): the server's answer read as the contract says, the client file
/// Google offers, what "Link account" sends, and both ways through against the demo server: the screens are pinned, so
/// the way to a checked account cannot quietly grow. feature: connect.google_setup
@MainActor @Suite(.serialized) struct GoogleSetupTests {
  static let id = "123456789012-abcdefghijklmnop.apps.googleusercontent.com"

  static func flow(fresh: Bool = true, path: String = "personal", accounts: [String] = [], start: GoogleSetup.Step? = nil, enrolled: Bool = true,
                   cache: GoogleSetupCache? = nil, backend: (any SectionsBackend)? = nil) async -> (GoogleSetupFlow, DemoBackend, RecordingBackend, Opened) {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoGoogleSetup(fresh: fresh, path: path, accounts: accounts)
    let rec = RecordingBackend(demo)
    let b: any SectionsBackend = backend ?? rec
    let m = ConnectionsModel(backend: b, fast: 0.02, slow: 0.05)
    let opened = Opened()
    let f = GoogleSetupFlow(connections: m, secrets: SecretsModel(backend: b, signer: TestSigner(), pollEvery: 0.02, pollFor: 0.2), start: start,
                            demoSetUpCode: enrolled ? DemoSecrets.code : nil, cache: cache, callTimeout: 2, linkTimeout: 5) { opened.urls.append($0) }
    await f.load()
    return (f, demo, rec, opened)
  }

  @MainActor final class Opened { var urls: [URL] = [] }

  // MARK: the answer and the file

  @Test func readsTheServersAnswer() throws {
    let json = """
    {"path":"external","paths":{"personal":["personal","apis","link","check"],"external":["project","consent","publish","client","apis","link","check"]},
     "done":{"personal":true,"project":true,"apis":false,"consent":true,"publish":true,"client":true,"link":true,"check":false},
     "next":{"personal":"apis","external":"apis"},"finished":false,"via":"server","clientType":"web",
     "redirectUris":[{"uri":"https://box.example.org/api/v1/connect/google/callback","required":true,"state":"missing"},{"uri":"http://localhost:8765/","required":false,"state":"ok"}],
     "links":{"personal":"https://console.cloud.google.com/auth/overview/personal?clientType=web","project":"https://console.cloud.google.com/projectcreate",
              "apis":"https://console.cloud.google.com/flows/enableapi?apiid=gmail.googleapis.com&project=1","consent":"https://evil.example/auth","publish":"http://console.cloud.google.com/auth/audience",
              "client":"https://console.cloud.google.com/auth/clients/create","clients":"https://console.cloud.google.com/auth/clients","permissions":"https://myaccount.google.com/permissions"},
     "client":{"set":true,"project":"123456789012","type":"web","path":"external","checkedAt":5},
     "accounts":[{"label":"home","email":"ann@gmail.com","parts":["gmail","calendar"],"actions":true,"triage":false,"linkedAt":9,"expiresAt":0},
                 {"label":"old","email":"","parts":null,"actions":false,"triage":false,"linkedAt":0,"expiresAt":0}],
     "testing":false,
     "check":{"at":10,"ok":false,"accounts":[{"label":"home","email":"ann@gmail.com","token":{"ok":true,"message":""},
       "apis":{"gmail":{"state":"ok","count":4210},"calendar":{"state":"disabled","count":0,"message":"off","fixUrl":"https://console.cloud.google.com/flows/enableapi?apiid=calendar-json.googleapis.com"},
               "contacts":{"state":"skipped","count":0}}}]},
     "login":null,"labelPattern":"^[a-z][a-z0-9_]{0,15}$"}
    """
    let s = try GoogleSetup.parse(Data(json.utf8))
    #expect(s.path == .external && s.via == .server && s.clientType == "web")
    #expect(s.steps(.external) == [.project, .consent, .publish, .client, .apis, .link, .check])
    #expect(s.done[.apis] == false && s.next[.external] == .apis)
    #expect(s.missingRedirect?.uri == "https://box.example.org/api/v1/connect/google/callback")
    #expect(s.links.consent == nil && s.links.publish == nil, "only Google Cloud's own https pages open")
    #expect(s.links.page(.apis)?.host() == "console.cloud.google.com" && s.links.page(.link) == nil)
    #expect(s.accounts[0].parts == [.gmail, .calendar] && s.accounts[0].actions && s.accounts[1].parts == nil)
    let row = try #require(s.check?.accounts.first)
    #expect(row.apis[.gmail] == .init(state: .ok, count: 4210))
    #expect(row.apis[.calendar]?.state == .disabled && row.apis[.calendar]?.fixUrl != nil)
    #expect(row.apis[.contacts]?.state == .skipped)
    #expect(throws: (any Error).self) { try GoogleSetup.parse(Data(#"{"connections":[]}"#.utf8)) }
  }

  @Test func readsTheClientFileGoogleOffers() {
    let web = #"{"web":{"client_id":"\#(Self.id)","project_id":"suslik-1","auth_uri":"https://accounts.google.com/o/oauth2/auth","client_secret":" GOCSPX-abc123 ","redirect_uris":["https://x/api/v1/connect/google/callback"]}}"#
    let read = GoogleClientFile.parse(Data(web.utf8))
    #expect(read?.clientId == Self.id && read?.type == "web")
    #expect(read?.clientSecret.hasPrefix("GOCSPX-") == true && read?.clientSecret.count == 13, "the secret, trimmed")
    let desktop = #"{"installed":{"client_id":"\#(Self.id)","client_secret":"GOCSPX-def"}}"#
    #expect(GoogleClientFile.parse(Data(desktop.utf8))?.type == "desktop")
    for bad in [#"{"web":{"client_id":"nope","client_secret":"x"}}"#, #"{"web":{"client_id":"\#(Self.id)"}}"#, "[]", "not json", #"{"type":"service_account"}"#] {
      #expect(GoogleClientFile.parse(Data(bad.utf8)) == nil, "\(bad)")
    }
    #expect(GoogleClientFile.validSecret("GOCSPX-abc") && !GoogleClientFile.validSecret(Self.id) && !GoogleClientFile.validSecret("1//token")
            && !GoogleClientFile.validSecret("has space") && !GoogleClientFile.validSecret(""))
  }

  @Test func linkAsksForWhatHeTicked() {
    let server = GoogleLinkBody(label: "work", parts: [.gmail, .contacts], actions: true, triage: true).json
    #expect(server["via"] as? String == "server" && server["redirectUri"] == nil)
    #expect(server["parts"] as? [String] == ["gmail", "contacts"] && server["actions"] as? Bool == true && server["triage"] as? Bool == true)
    let here = GoogleLinkBody(label: "home", redirectUri: "http://127.0.0.1:5000/", parts: [.calendar], triage: true).json
    #expect(here["redirectUri"] as? String == "http://127.0.0.1:5000/" && here["via"] == nil)
    #expect(here["triage"] as? Bool == false, "archiving needs Gmail")
    let c = SecretChange.googleClient(id: Self.id, secret: "GOCSPX-x", type: "web", path: .personal, reason: "r")
    #expect(c.op == "google.client" && c.applies && SecretsOps.all.contains("google.client"))
    #expect(c.args["clientId"] as? String == Self.id && c.args["type"] as? String == "web" && c.args["path"] as? String == "personal")
  }

  // MARK: both ways through

  /// One account: choose, save the client (one confirmation), turn the APIs on, link, check. Four steps.
  @Test func oneAccountIsFourSteps() async throws {
    let (f, _, rec, opened) = await Self.flow()
    #expect(f.step == .choose && f.position == nil && f.result == .skipped)
    f.choose(.personal)
    #expect(f.step == .personal && f.position! == (1, 4))
    #expect(!f.canGoOn, "the client is not saved yet")
    f.openPage()
    #expect(opened.urls.last?.absoluteString.contains("/auth/overview/personal") == true)

    // a secret that is not the client's: refused in the server's words, the fields kept for another try
    let id = SecretEntry(), secret = SecretEntry()
    id.value = Self.id; secret.value = "GOCSPX-wrong-one"
    await f.saveClient(id: id, secret: secret)
    #expect(f.problem == .refused("Not saved: this secret is not the client's secret. Copy it again, or add a new secret to the client and use that"))
    #expect(id.value.isEmpty && secret.value.isEmpty, "sent: emptied")
    // the file Google offers fills both
    f.read(file: Data(#"{"web":{"client_id":"\#(Self.id)","client_secret":"GOCSPX-right"}}"#.utf8), into: id, secret: secret)
    #expect(id.value == Self.id && secret.value == "GOCSPX-right" && f.problem == nil)
    await f.saveClient(id: id, secret: secret)
    #expect(f.setup?.client.set == true && f.setup?.client.path == .personal && f.canGoOn)
    let sent = try #require(rec.calls.first { $0.hasPrefix("POST api/v1/secrets/changes") && $0.contains("GOCSPX-right") })
    #expect(sent.contains(#"\"op\":\"google.client\""#) && sent.contains(#"\"type\":\"web\""#) && sent.contains(#"\"path\":\"personal\""#))

    f.next()
    #expect(f.step == .apis && f.canGoOn)
    f.openPage()
    #expect(opened.urls.last?.absoluteString.contains("project=123456789012") == true, "the APIs page opens the client's project")
    f.next()
    #expect(f.step == .link && !f.canGoOn && f.label == "personal" && f.canLink)
    f.parts.remove(.contacts)
    f.link()
    await until("the account linked") { f.setup?.accounts.isEmpty == false }
    #expect(opened.urls.last?.host() == "accounts.google.com")
    let start = try #require(rec.calls.first { $0.hasPrefix("POST api/v1/connect/google/login") })
    #expect(start.contains(#""via":"server""#) && start.contains(#""parts":["gmail","calendar"]"#) && !start.contains("redirectUri"))
    #expect(f.setup?.accounts.first?.parts == [.gmail, .calendar])
    #expect(f.canGoOn)
    f.next()
    #expect(f.step == .check)
    await f.runCheck()
    let row = try #require(f.setup?.check?.accounts.first)
    #expect(row.apis[.gmail]?.count == 48_210 && row.apis[.contacts]?.state == .skipped)
    #expect(f.setup?.finished == true && f.result == .done)
    #expect(f.screens == [.choose, .personal, .apis, .link, .check])
  }

  /// Several accounts: the External way, the warning screen's steps, and a second account.
  @Test func severalAccountsTakeTheExternalWay() async throws {
    let (f, _, _, opened) = await Self.flow()
    f.choose(.external)
    #expect(f.steps == [.project, .consent, .publish, .client, .apis, .link, .check] && f.step == .project && f.canGoOn)
    for page in ["/projectcreate", "/auth/overview", "/auth/audience"] {
      f.openPage()
      #expect(opened.urls.last?.path().hasSuffix(page) == true, "\(page)")
      f.next()
    }
    #expect(f.step == .client && !f.canGoOn)
    let id = SecretEntry(), secret = SecretEntry()
    id.value = Self.id; secret.value = "GOCSPX-right"
    await f.saveClient(id: id, secret: secret)
    #expect(f.setup?.client.path == .external)
    f.next(); f.next()
    #expect(f.step == .link)
    f.link()
    await until("the first account linked") { f.setup?.accounts.count == 1 }
    f.linkAnother()
    #expect(f.adding && f.label == "work")
    f.link()
    await until("the second account linked") { f.setup?.accounts.count == 2 }
    #expect(f.setup?.accounts.map(\.email) == ["alex@example.com", "alex@northwind.example"])
    #expect(!f.adding)
    f.back()
    #expect(f.step == .apis && f.position! == (5, 7))
  }

  /// A server that has the client already (another Mac, Settings ▸ Secrets): the wizard opens where he is; Add Account
  /// opens on the link; a Mac not set up for changes is set up first, then the client is saved.
  @Test func opensWhereHeIs() async throws {
    let (f, _, _, _) = await Self.flow(fresh: false, path: "", accounts: ["personal"])
    #expect(f.path == .external && f.step == .check, "client and account there: the check is next")
    let (g, _, _, _) = await Self.flow(fresh: false, path: "", accounts: ["personal"], start: .link)
    #expect(g.step == .link && g.label == "work")
    let (h, _, _, _) = await Self.flow(enrolled: false)
    h.choose(.personal)
    let id = SecretEntry(), secret = SecretEntry()
    id.value = Self.id; secret.value = "GOCSPX-right"
    await h.saveClient(id: id, secret: secret)
    #expect(h.step == .setUpMac)
    await h.setUpMac(code: DemoSecrets.code, name: "Mac · test")
    #expect(h.step == .personal && h.setup?.client.set == true)
  }

  // MARK: fast and offline

  /// The last answer opens the wizard at once from this Mac's disk, with no sign-in in it; offline, it says so.
  @Test func opensFromTheLastAnswerAndSaysWhenOffline() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("google-setup-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    var cache = GoogleSetupCache(url: url, key: "https://box.example.org")
    cache.persist = writeProtectedFixture
    let (f, _, _, _) = await Self.flow(fresh: false, path: "personal", accounts: ["personal"], cache: cache)
    #expect(f.setup?.accounts.count == 1)
    let kept = try String(contentsOf: url, encoding: .utf8)
    #expect(kept.contains("alex@example.com") && !kept.contains("GOCSPX") && !kept.contains("\"login\""))
    #expect(GoogleSetupCache(url: url, key: "https://other.example").read() == nil, "another server's answer is not shown")

    let (g, _, _, _) = await Self.flow(cache: cache, backend: Offline())
    #expect(g.offline && g.loadProblem == nil && g.setup?.accounts.first?.email == "alex@example.com", "what the server said last")
    #expect(g.step == .check)
    await g.runCheck()
    #expect(g.problem == .couldNotCheck && !g.checking)
    let (h, _, _, _) = await Self.flow(backend: Offline())
    #expect(h.setup == nil && h.loadProblem != nil)
  }

  /// A wait for work that never ends ends at its deadline, with the server's "did not answer in time". The work takes
  /// an hour, so ending at all is the proof; the time it took is only checked against that hour (2 s was red on a busy
  /// Mac, run 48755210005, though the deadline had worked).
  /// The deadline ends a wait, by stopping the work (here an hour's sleep), and says so. Checked by what happened,
  /// not by the clock: the work saw itself cancelled before withDeadline returned (a busy Mac took over 2 s to run
  /// it, and a clock bound loose enough for that proves little).
  @Test(.timeLimit(.minutes(2))) func everyWaitEnds() async throws {
    let stopped = Mutex(false)
    await #expect(throws: GatewayError.self) {
      try await withDeadline(0.2) {
        do { try await Task.sleep(for: .seconds(3600)) } catch { stopped.withLock { $0 = true }; throw error }
        return 1
      }
    }
    #expect(stopped.withLock { $0 }, "ended at its deadline by stopping the work, not with the work")
    #expect(try await withDeadline(1) { 7 } == 7)
  }

  final class Offline: SectionsBackend, @unchecked Sendable {
    func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
      throw GatewayError(status: 0, message: "The Internet connection appears to be offline.")
    }
  }
}
