import Foundation
import Testing
@testable import SuslikKit

/// An app that stops updating is said, never left silent (feature: updates): the server's `devices` read as the
/// contract says, this Mac's own warning from the server's word and its updater's, and each device's row on
/// Settings ▸ Updates. The words never say "stuck".
@Suite struct UpdateHealthTests {
  static let now = Date(timeIntervalSince1970: 1_800_000_000)
  static let t = now.timeIntervalSince1970

  static func stuck(_ behind: Int = 34) -> UpdatesInfo.Device {
    .init(id: 63, name: "MacBook Pro", platform: "mac", isSelf: true, version: "2.1.135", reportedAt: t - 600, latest: "2.1.169",
          behind: behind, behindSince: t - 3 * 86_400 - 60, state: .stuck)
  }

  @Test func theDevicesAreReadAsTheContractSays() throws {
    let u = try UpdatesInfo.parse(Data("""
    {"server":null,"apps":{"android":null,"mac":null},"devices":[
      {"id":63,"name":"MacBook Pro","platform":"mac","self":true,"version":"2.1.135","build":20261204,"reportedAt":1799999400,
       "latest":"2.1.169","behind":34,"behindSince":1799740740,"state":"stuck",
       "update":{"checkedAt":1799990000,"problem":"No network","pending":false,"available":null}},
      {"id":7,"name":"Pixel","platform":"android","self":false,"version":"2.1.114","behind":0,"state":"current","update":null},
      {"id":8,"name":"Tablet","platform":null,"state":"sleeping"},
      {"name":"no id"}]}
    """.utf8))
    #expect(u.devices.map(\.id) == [63, 7, 8], "a device that does not decode is left out, not the list")
    #expect(u.me?.id == 63 && u.me?.state == .stuck && u.me?.behind == 34 && u.me?.update?.problem == "No network")
    #expect(u.devices[2].state == .unknown, "a state this app does not know says nothing")
    let old = try UpdatesInfo.parse(Data(#"{"server":null,"apps":{}}"#.utf8))
    #expect(old.devices.isEmpty && old.me == nil, "an older server: no devices")
  }

  @Test func farBehindSaysHowFarHowLongAndWhatToDo() {
    let w = UpdateHealth.warning(me: Self.stuck(), newer: "2.1.169", local: .init(), now: Self.now)
    #expect(w?.title == "This Mac is 34 versions behind.")
    #expect(w?.detail == "Newer versions have been out for 3 days. Updates haven't been installing by themselves. Install this one now, or download it.")
    #expect(w?.offersDownload == true)
    // What this Mac knows of why comes instead of the general line.
    let pending = UpdateHealth.Local(pendingSince: Self.now.addingTimeInterval(-7 * 3600), pendingVersion: "2.1.169")
    #expect(UpdateHealth.warning(me: Self.stuck(), newer: "2.1.169", local: pending, now: Self.now)?.detail
            == "Newer versions have been out for 3 days. Version 2.1.169 is downloaded and waits for Suslik to restart.")
    // (The plural, "1 version", is the app's catalog's: PluralGuardTests.)
    #expect(UpdateHealth.warning(me: Self.stuck(), newer: nil, local: .init(), device: "phone", now: Self.now)?.title == "This phone is 34 versions behind.")
  }

  @Test func onlyBehindOrUpToDateSaysNothing() {
    var me = Self.stuck(); me.state = .behind
    #expect(UpdateHealth.warning(me: me, newer: "2.1.169", local: .init(), now: Self.now) == nil, "behind is not a warning")
    me.state = .current; me.behind = 0
    #expect(UpdateHealth.warning(me: me, newer: nil, local: .init(problem: "x"), now: Self.now) == nil, "nothing newer: nothing to install")
    #expect(UpdateHealth.warning(me: nil, newer: nil, local: .init(), now: Self.now) == nil)
  }

  @Test func aNewerVersionItCannotInstallIsSaid() {
    let here = UpdateHealth.Local(location: "Suslik is running from the disk image. Drag it to Applications and open it from there.")
    let w = UpdateHealth.warning(me: nil, newer: "2.1.169", local: here, now: Self.now)
    #expect(w == .init(title: "Suslik can't install version 2.1.169.", detail: here.location!, offersDownload: true))
    let failed = UpdateHealth.warning(me: nil, newer: "2.1.169", local: .init(problem: "The last update didn't install: no space."), now: Self.now)
    #expect(failed?.detail == "The last update didn't install: no space." && failed?.offersDownload == true)
  }

  @Test func aDownloadedUpdateWaitingTooLongIsSaid() {
    let soon = UpdateHealth.Local(pendingSince: Self.now.addingTimeInterval(-3600), pendingVersion: "2.1.169")
    #expect(UpdateHealth.warning(me: nil, newer: "2.1.169", local: soon, now: Self.now) == nil, "an hour: it installs when the Mac is left alone")
    let long = UpdateHealth.Local(pendingSince: Self.now.addingTimeInterval(-7 * 3600), pendingVersion: "2.1.169")
    let w = UpdateHealth.warning(me: nil, newer: "2.1.169", local: long, now: Self.now)
    #expect(w == .init(title: "Version 2.1.169 is ready to install.", detail: "It's downloaded and waits for Suslik to restart.", offersDownload: false))
  }

  @Test func automaticChecksOffIsAReason() {
    #expect(UpdateHealth.reason(.init(automatic: false), now: Self.now) == "Automatic update checks are off (Settings ▸ General).")
    #expect(UpdateHealth.reason(.init(), now: Self.now) == nil)
    // Where it runs from comes first: nothing else can be fixed until it is moved.
    let here = UpdateHealth.Local(problem: "The last update didn't install: no space.", location: "Suslik is running from the disk image.")
    #expect(UpdateHealth.reason(here, now: Self.now) == "Suslik is running from the disk image.")
    #expect(UpdateHealth.warning(me: Self.stuck(), newer: nil, local: here, now: Self.now)?.detail
            == "Newer versions have been out for 3 days. Suslik is running from the disk image.")
  }

  @Test func eachDeviceRowSaysItsStateInPlainWords() {
    let stuck = UpdateHealth.row(Self.stuck(), now: Self.now)
    #expect(stuck.badge?.text == "34 versions behind" && stuck.badge?.tone == .warn)
    #expect(stuck.lines == ["Version 2.1.135", "Newer versions have been out for 3 days."])
    var behind = Self.stuck(); behind.state = .behind
    let b = UpdateHealth.row(behind, now: Self.now)
    #expect(b.badge?.text == "Update available (2.1.169)" && b.badge?.tone == .busy && b.lines == ["Version 2.1.135"])
    var current = Self.stuck(); current.state = .current
    #expect(UpdateHealth.row(current, now: Self.now).badge?.text == "Up to date")
    let unknown = UpdateHealth.row(.init(id: 1, name: "iPhone"), now: Self.now)
    #expect(unknown.badge == nil && unknown.lines == ["Version not reported"])
    var problem = Self.stuck(); problem.update = .init(problem: "The last update didn't install: no space.")
    #expect(UpdateHealth.row(problem, now: Self.now).lines.last == "The last update didn't install: no space.")
    for d in [Self.stuck(), behind, current] {
      let r = UpdateHealth.row(d, now: Self.now)
      let said = (r.lines + [r.badge?.text ?? ""]).joined(separator: " ").lowercased()
      #expect(said.contains("stuck") == false, "\(said)")
    }
  }

  @Test func durations() {
    #expect(UpdateHealth.duration(600) == UpdateHealth.duration(3600), "under an hour reads as one")
    #expect(UpdateHealth.duration(47 * 3600) == "47 hours")
    #expect(UpdateHealth.duration(49 * 3600) == "2 days")
  }

  @Test func theReportCarriesTheUpdateCheckOnlyWhenThereIsOne() throws {
    var d = Diagnostics(appVersionName: "2.1.135", appVersionCode: 5, model: "Mac", notificationsPermission: true, notificationsEnabled: true,
                        backgroundConnection: true)
    #expect(!String(decoding: d.body, as: UTF8.self).contains("updates"))
    d.updates = ["checkedAt": .number(1_800_000_000), "pending": .bool(true), "problem": .string("No network")]
    let json = try JSONSerialization.jsonObject(with: d.body) as? [String: Any]
    let u = json?["updates"] as? [String: Any]
    #expect(u?["pending"] as? Bool == true && u?["problem"] as? String == "No network")
    #expect(try JSONDecoder().decode(Diagnostics.self, from: d.body) == d)
  }
}
