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

  @Test func theDemo() {
    let a = UpdatesInfo.Demo.updateAvailable(app: "2.1.4")
    #expect(a.server?.state == .updateAvailable("v1.3.0") && a.server?.changes.count == 2 && a.newerMac(than: "2.1.4", build: nil) == "2.2.0")
    let b = UpdatesInfo.Demo.upToDate(app: "2.1.4")
    #expect(b.server?.state == .upToDate && b.server?.current?.version == "v1.3.0" && b.newerMac(than: "2.1.4", build: nil) == nil)
  }
}
