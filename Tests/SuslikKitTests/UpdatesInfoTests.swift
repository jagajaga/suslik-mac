import Foundation
import Testing
@testable import SuslikKit

/// Settings ▸ Updates (feature: updates): GET /api/v1/updates read as the contract says, where the server stands, the
/// Mac app's newer build, and a server without the call (404, or `server: null`).
@Suite struct UpdatesInfoTests {
  static func info(_ s: String) throws -> UpdatesInfo { try UpdatesInfo.parse(Data(s.utf8)) }

  @Test func anUpdateIsAvailable() throws {
    let u = try Self.info("""
    {"server":{"running":"v1.2.0","commit":"6e67cf4","latest":"v1.3.0","newer":true,"checkedAt":1764500000,"problem":null,
      "changes":[{"version":"v1.3.0","date":"2026-11-28","new":["A"],"fixed":["B"],"security":["C"]},
                 {"version":"v1.2.1","date":null,"new":[],"fixed":["D"],"security":[]}],
      "current":{"version":"v1.2.0","date":"2026-11-10","new":["E"],"fixed":[],"security":[]},
      "updateNow":{"available":false,"detail":"Soon."}},
     "apps":{"android":{"version":"1.3.0","publishedAt":1764400000},"mac":{"version":"2.2.0","build":"20261128120000","publishedAt":null}}}
    """)
    let s = try #require(u.server)
    #expect(s.state == .updateAvailable("v1.3.0"))
    #expect(s.changes.map(\.version) == ["v1.3.0", "v1.2.1"] && s.changes[0].security == ["C"] && s.changes[1].date == nil)
    #expect(s.current?.new == ["E"] && s.checkedAt == 1_764_500_000 && s.updateNow == .init(available: false, detail: "Soon."))
    #expect(s.changes[0].day != nil && s.changes[1].day == nil)
    #expect(u.apps.mac?.version == "2.2.0" && u.apps.android?.version == "1.3.0")
  }

  @Test func upToDate() throws {
    let u = try Self.info(#"{"server":{"running":"v1.3.0","latest":"v1.3.0","newer":false,"checkedAt":1,"changes":[],"current":{"version":"v1.3.0"}},"apps":{"android":null,"mac":null}}"#)
    #expect(u.server?.state == .upToDate && u.server?.current?.isEmpty == true && u.apps.mac == nil)
  }

  @Test func neverCheckedAndCheckFailed() throws {
    let never = try Self.info(#"{"server":{"running":"v1.2.0","latest":null,"newer":false,"checkedAt":null,"problem":"never_checked"}}"#)
    #expect(never.server?.state == .neverChecked && never.server?.changes == [])
    let failed = try Self.info(#"{"server":{"running":"v1.2.0","latest":"v1.2.0","newer":false,"checkedAt":5,"problem":"check_failed"}}"#)
    #expect(failed.server?.state == .checkFailed)
    // A newer release known from before the failed check is still newer.
    let stale = try Self.info(#"{"server":{"running":"v1.2.0","latest":"v1.3.0","newer":true,"checkedAt":5,"problem":"check_failed"}}"#)
    #expect(stale.server?.state == .updateAvailable("v1.3.0"))
    // An untagged build with no check yet: never checked, not "up to date".
    let untagged = try Self.info(#"{"server":{"running":"untagged","newer":false,"problem":"never_checked"}}"#)
    #expect(untagged.server?.state == .neverChecked)
  }

  /// A server older than the call answers 404: no info, not an error. A new gateway without the connector's part
  /// answers `server: null`. Other failures stay errors.
  @Test func anOlderServer() async throws {
    let none = try await UpdatesInfo.read { throw GatewayError(status: 404, message: "Not found") }
    #expect(none == nil)
    let noServer = try await UpdatesInfo.read { Data(#"{"server":null,"apps":{"mac":{"version":"2.2.0"}}}"#.utf8) }
    #expect(noServer?.server == nil && noServer?.apps.mac?.version == "2.2.0")
    await #expect(throws: GatewayError.self) { _ = try await UpdatesInfo.read { throw GatewayError(status: 502, message: "Bad gateway") } }
    await #expect(throws: GatewayError.self) { _ = try await UpdatesInfo.read { Data("not json".utf8) } }
  }

  @Test func theMacAppsNewerBuild() {
    func info(_ v: String, _ b: String? = nil) -> UpdatesInfo {
      UpdatesInfo(server: nil, apps: .init(mac: .init(version: v, build: b)))
    }
    #expect(info("2.2.0").newerMac(than: "2.1.4", build: "20261116190630") == "2.2.0")
    #expect(info("2.1.4").newerMac(than: "2.1.4", build: "20261116190630") == nil)
    #expect(info("2.1.4", "20261128120000").newerMac(than: "2.1.4", build: "20261116190630") == "2.1.4")
    #expect(info("2.1.3", "20261128120000").newerMac(than: "2.1.4", build: "20261116190630") == nil)
    #expect(info("2.10.0").newerMac(than: "2.9.9", build: nil) == "2.10.0")
    #expect(UpdatesInfo(server: nil).newerMac(than: "2.1.4", build: nil) == nil)
    #expect(UpdatesInfo.compare("v1.10.0", "1.9.2") == .orderedDescending && UpdatesInfo.compare("1.2", "v1.2.0") == .orderedSame)
  }

  /// The server's newer fields: a development build's changes by day and the apps' releases with their notes.
  @Test func whatsNewAndAppReleases() throws {
    let u = try Self.info("""
    {"server":{"running":"untagged","commit":"fc726d72","newer":false,"checkedAt":5,"problem":null,
      "whatsNew":{"since":"v1.2.0","days":[{"date":"2026-12-02","items":["Новые заметки", "  B  "]},
                                           {"date":"2026-12-01","items":[]},{"date":"2026-11-30","items":["C"]}]}},
     "apps":{"mac":{"version":"2.1.5","build":"20261202100000","releases":[
        {"version":"2.1.5","build":20261202100000,"date":"2026-12-02","notes":["New one"]},
        {"version":"2.1.4","build":20261128120000,"date":null,"notes":["Mine","Shared"]},
        {"version":"2.1.4","build":20261120120000,"notes":["Older build"]},
        {"version":"2.1.3","build":null,"date":"2026-11-10","notes":[]},
        {"build":7}]},
      "android":{"version":"1.3.0","releases":[{"version":"1.3.0","build":"130","notes":["Android"]}]}}}
    """)
    let s = try #require(u.server)
    // A development build with no newer release known: not called up to date.
    #expect(s.state == .development)
    let tagged = try Self.info(#"{"server":{"running":"untagged","latest":"v1.2.0","newer":false}}"#)
    #expect(tagged.server?.state == .upToDate)
    #expect(s.whatsNew?.since == "v1.2.0")
    // Empty days are dropped, items trimmed, text untouched.
    #expect(s.whatsNew?.days.map(\.date) == ["2026-12-02", "2026-11-30"])
    #expect(s.whatsNew?.days.first?.items == ["Новые заметки", "B"] && s.whatsNew?.days.first?.day != nil)
    let mac = try #require(u.apps.mac)
    // A release without a version is skipped, not the whole list.
    #expect(mac.releases.map(\.version) == ["2.1.5", "2.1.4", "2.1.4", "2.1.3"] && mac.releases[1].date == nil)
    #expect(mac.releases[0].build == 20_261_202_100_000 && mac.releases[3].build == nil && mac.releases[3].notes.isEmpty)
    #expect(u.apps.android?.releases.first?.build == 130)
    // The installed build's notes; the same version's other build is not it.
    #expect(u.installedMacRelease(version: "2.1.4", build: "20261128120000")?.notes == ["Mine", "Shared"])
    #expect(u.installedMacRelease(version: "2.1.4", build: "20261120120000")?.notes == ["Older build"])
    #expect(u.installedMacRelease(version: "2.1.3", build: nil) == nil)   // no notes: nothing to show
    #expect(u.installedMacRelease(version: "2.0.0", build: nil) == nil)
    // What is newer than the installed one, newest first.
    #expect(u.newerMacNotes(than: "2.1.4", build: "20261120120000") == ["New one", "Mine", "Shared"])
    #expect(u.newerMacNotes(than: "2.1.5", build: "20261202100000") == [])
  }

  @Test func withoutTheNewFields() throws {
    let u = try Self.info(#"{"server":{"running":"v1.2.0","newer":false,"checkedAt":5},"apps":{"mac":{"version":"2.1.4","build":"1"},"android":{"version":"1.3.0"}}}"#)
    #expect(u.server?.whatsNew == nil && u.apps.mac?.releases == [] && u.apps.android?.releases == [])
    #expect(u.installedMacRelease(version: "2.1.4", build: "1") == nil && u.newerMacNotes(than: "2.0.0", build: nil) == [])
    // Mistyped new fields read as absent, the rest still read.
    let odd = try Self.info(#"{"server":{"running":"v1.2.0","whatsNew":"soon"},"apps":{"mac":{"version":"2.1.4","build":7,"releases":{}}}}"#)
    #expect(odd.server?.whatsNew == nil && odd.server?.running == "v1.2.0" && odd.apps.mac?.build == "7" && odd.apps.mac?.releases == [])
    let noDays = try Self.info(#"{"server":{"running":"untagged","whatsNew":{"since":null,"days":[]}}}"#)
    #expect(noDays.server?.whatsNew?.days == [] && noDays.server?.whatsNew?.since == nil)
  }

  @Test func theDemo() {
    let a = UpdatesInfo.Demo.updateAvailable(app: "2.1.4")
    #expect(a.server?.state == .updateAvailable("v1.3.0") && a.server?.changes.count == 2 && a.newerMac(than: "2.1.4", build: nil) == "2.2.0")
    let b = UpdatesInfo.Demo.upToDate(app: "2.1.4")
    #expect(b.server?.state == .upToDate && b.server?.current?.version == "v1.3.0" && b.newerMac(than: "2.1.4", build: nil) == nil)
    #expect(a.newerMacNotes(than: "2.1.4", build: nil).count == 2 && b.installedMacRelease(version: "2.1.4", build: nil) != nil)
    let c = UpdatesInfo.Demo.development(app: "2.1.4")
    #expect(c.server?.running == "untagged" && c.server?.whatsNew?.days.count == 3 && c.server?.state == .development)
  }

  /// `server.local`: the install's declared code changes, the update one holds back, and drift. An older server sends
  /// none (nil); an odd entry is dropped, not the whole page.
  @Test func localChanges() throws {
    let u = try Self.info("""
    {"server":{"running":"v1.2.0","latest":"v1.4.0","newer":true,"local":{
      "changes":[{"id":"01-gmail-retry","title":"Retry Gmail","reason":"Timeouts","state":"blocked","detail":"Conflicts","date":"2026-11-12"},
                 {"id":"02-rooms","title":"Short room names","reason":"Too long","state":"applied","detail":null,"date":null},
                 {"id":"03-voice","title":"","reason":"x","state":"retired"},
                 {"id":"04-later","title":"Later","reason":"y","state":"something-new"},
                 {"title":"no id"}],
      "waiting":{"release":"v1.4.0","patch":"01-gmail-retry","detail":"The sync was rewritten"},
      "drift":true}}}
    """)
    let l = try #require(u.server?.local)
    #expect(l.changes.map(\.id) == ["01-gmail-retry", "02-rooms", "03-voice", "04-later"])
    #expect(l.changes.map(\.state) == [.blocked, .applied, .retired, .applied])
    #expect(l.changes[2].title == "03-voice" && l.changes[0].detail == "Conflicts" && l.changes[1].detail == nil)
    #expect(l.waiting == .init(release: "v1.4.0", patch: "01-gmail-retry", detail: "The sync was rewritten"))
    #expect(l.blocking?.id == "01-gmail-retry" && l.drift)
    let old = try Self.info(#"{"server":{"running":"v1.2.0"}}"#)
    #expect(old.server?.local == nil)
    let bare = try Self.info(#"{"server":{"running":"v1.2.0","local":{"changes":[]}}}"#)
    #expect(bare.server?.local == .init(changes: [], waiting: nil, drift: false))
  }

  /// `waiting.rework` (ui-truth 2.18): the rework he asked for is the server's, asked (since when) or ready. null is
  /// none asked; a state this app does not know is none; an older server sends no field at all (`saysRework` false).
  @Test func theReworkIsTheServers() throws {
    func waiting(_ rework: String?) throws -> UpdatesInfo.Local.Waiting? {
      let field = rework.map { #","rework":\#($0)"# } ?? ""
      return try Self.info(#"{"server":{"running":"v1.2.0","local":{"changes":[],"waiting":{"release":"v1.4.0","patch":"01-a","detail":""\#(field)}}}}"#)
        .server?.local?.waiting
    }
    let asked = try #require(try waiting(#"{"state":"asked","at":1796000000}"#))
    #expect(asked.saysRework && asked.rework == .init(state: .asked, at: Date(timeIntervalSince1970: 1_796_000_000)))
    #expect(try waiting(#"{"state":"ready","at":null}"#)?.rework == .init(state: .ready, at: nil))
    #expect(try waiting(#"{"state":"asked","at":"2026-12-05"}"#)?.rework == .init(state: .asked, at: nil))
    let none = try #require(try waiting("null"))
    #expect(none.saysRework && none.rework == nil)
    #expect(try waiting(#"{"state":"working","at":1}"#)?.rework == nil)
    let older = try #require(try waiting(nil))
    #expect(!older.saysRework && older.rework == nil)
    // Kept as it came (the offline copy): a server that said it still says it.
    for w in [asked, none, older] {
      #expect(try JSONDecoder().decode(UpdatesInfo.Local.Waiting.self, from: try JSONEncoder().encode(w)) == w)
    }
  }

  /// A change whose reworked version is kept reads `reworked` (server #29), never as applied or blocked; the demo's
  /// ready rework says it too.
  @Test func aReworkedChangeIsReworked() async throws {
    let u = try Self.info(#"{"server":{"running":"v1.2.0","local":{"changes":[{"id":"01-a","title":"A","reason":"r","state":"reworked"}],"waiting":{"release":"v1.4.0","patch":"01-a","detail":"","rework":{"state":"ready","at":1796000000}}}}}"#)
    #expect(u.server?.local?.changes.first?.state == .reworked)
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoRework(.ready)
    #expect(try await demo.updates()?.server?.local?.blocking?.state == .reworked)
  }

  /// The demo's local changes: applied, retired and one blocking v1.3.0; dropping it lets the update go, and only a
  /// blocked change can be dropped or reworked (409), as the server answers.
  @Test func demoLocalChanges() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let l = try #require(try await demo.updates()?.server?.local)
    #expect(Set(l.changes.map(\.state)) == [.applied, .retired, .blocked] && l.waiting?.release == "v1.3.0")
    await #expect(throws: GatewayError.self) { try await demo.localChange(id: "02-calendar-names", action: .drop) }
    await #expect(throws: GatewayError.self) { try await demo.localChange(id: "nope", action: .drop) }
    #expect(l.waiting?.saysRework == true && l.waiting?.rework == nil)
    try await demo.localChange(id: "01-gmail-retry", action: .rework)
    #expect(try await demo.updates()?.server?.local?.waiting?.rework?.state == .asked)
    try await demo.localChange(id: "01-gmail-retry", action: .drop)
    let after = try #require(try await demo.updates()?.server?.local)
    #expect(after.waiting == nil && after.changes.first { $0.id == "01-gmail-retry" }?.state == .dropped)
  }
}

/// The server's update channel (feature: updates): `channel` of GET /api/v1/updates, and PUT /api/v1/updates/channel.
@Suite struct UpdateChannelTests {
  @Test func readsTheChannel() throws {
    #expect(try UpdatesInfoTests.info(#"{"server":null,"channel":"stable"}"#).channel == .stable)
    #expect(try UpdatesInfoTests.info(#"{"server":null,"channel":"upstream"}"#).channel == .upstream)
    // An older server (no field, or null) and a channel this app does not know: none, so no choice is shown.
    #expect(try UpdatesInfoTests.info(#"{"server":null}"#).channel == nil)
    #expect(try UpdatesInfoTests.info(#"{"server":null,"channel":null}"#).channel == nil)
    #expect(try UpdatesInfoTests.info(#"{"server":null,"channel":"nightly"}"#).channel == nil)
    #expect(try UpdatesInfoTests.info(#"{"server":null,"channel":7}"#).channel == nil)
  }

  @Test func theAnswerAndTheBody() throws {
    #expect(try UpdatesInfo.Channel.parse(Data(#"{"channel":"upstream"}"#.utf8)) == .upstream)
    #expect(throws: GatewayError.self) { try UpdatesInfo.Channel.parse(Data(#"{"channel":"beta"}"#.utf8)) }
    #expect(throws: GatewayError.self) { try UpdatesInfo.Channel.parse(Data("{}".utf8)) }
    #expect(UpdatesInfo.Channel.stable.body == ["channel": "stable"] && UpdatesInfo.Channel.upstream.body == ["channel": "upstream"])
  }

  /// The contract's refusals in plain words, never a bare code.
  @Test func refusalsInPlainWords() {
    func e(_ status: Int, _ json: String) -> GatewayError {
      let msg = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["error"] as? String
      return GatewayError(status: status, message: msg ?? PlainReason.status(status), body: Data(json.utf8))
    }
    let words = UpdatesInfo.Channel.problem
    #expect(words(e(403, #"{"error":"owner_only"}"#)) == "Only the server's owner can change the update channel.")
    #expect(words(e(400, #"{"error":"bad_channel"}"#)).hasPrefix("Your server can't change its update channel yet."))
    #expect(words(e(404, #"{"error":"not_found"}"#)) == words(e(400, #"{"error":"bad_channel"}"#)))
    #expect(words(e(503, #"{"error":"connector_unreachable"}"#)) == "Your server's updater isn't answering right now. Try again in a minute.")
    #expect(words(e(500, #"{"error":"internal"}"#)) == PlainReason.status(500))
    #expect(words(e(409, #"{"error":"The channel is changing already."}"#)) == "The channel is changing already.")
  }

  /// The demo keeps the channel it was set to, as the server does.
  @Test func theDemoRoundTrip() async throws {
    let demo = DemoBackend(wordDelay: 0)
    #expect(try await demo.updates()?.channel == .stable)
    #expect(try await demo.setUpdateChannel(.upstream) == .upstream)
    #expect(try await demo.updates()?.channel == .upstream)
  }
}

extension StubbedNetworkTests {
  /// PUT /api/v1/updates/channel as the contract says, the network stubbed.
  @Suite struct UpdateChannelGatewayTests {
    func client() -> GatewayClient {
      StubURLProtocol.reset()
      return GatewayClient(server: "https://gw.example.test", token: "t", protocols: [StubURLProtocol.self])
    }

    @Test func putsTheChannelAndReadsTheAnswer() async throws {
      let c = client()
      StubURLProtocol.reply { _ in (200, Data(#"{"channel":"upstream"}"#.utf8)) }
      #expect(try await c.setUpdateChannel(.upstream) == .upstream)
      let sent = try #require(StubURLProtocol.requests.last)
      #expect(sent.httpMethod == "PUT" && sent.url?.path == "/api/v1/updates/channel")
      #expect(sent.value(forHTTPHeaderField: "Content-Type") == "application/json" && sent.value(forHTTPHeaderField: "Authorization") == "Bearer t")
      #expect(StubURLProtocol.json(sent) == ["channel": "upstream"])
    }

    @Test func refusalsKeepTheirStatusAndCode() async throws {
      let c = client()
      for (status, code) in [(400, "bad_channel"), (403, "owner_only"), (503, "connector_unreachable"), (404, "not_found")] {
        StubURLProtocol.reply { _ in (status, Data(#"{"error":"\#(code)"}"#.utf8)) }
        do { _ = try await c.setUpdateChannel(.stable); Issue.record("no refusal for \(status)") }
        catch let e as GatewayError {
          #expect(e.status == status)
          #expect(!UpdatesInfo.Channel.problem(e).contains(code), "\(code) said as words")
        }
      }
    }
  }
}
