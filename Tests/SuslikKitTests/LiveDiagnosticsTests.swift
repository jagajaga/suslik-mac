import Foundation
import Testing
@testable import SuslikKit

/// The live diagnostics report (feature: live.session): what the capture saw, never names or sound.
@Suite struct LiveDiagnosticsTests {
  @Test func theReportListsProcessesAndTrimsOwnersNames() {
    let d = LiveDiagnostics()
    d.begin(["header"])
    let chrome = CallApps.Process(id: 41, bundleID: "com.google.Chrome.helper", playing: true, pid: 812)
    let unknown = CallApps.Process(id: 12, bundleID: "", playing: false, pid: 90)
    d.processes([chrome, unknown], why: "start")
    d.processes([unknown, chrome], why: "tick")
    d.note("tap: AudioDeviceStart → 0")
    let r = d.report()
    #expect(r.hasPrefix("header\n"))
    #expect(r.contains("processes (start), 2: ? pid 90 obj 12; com.google.Chrome.helper pid 812 obj 41 PLAYING"))
    #expect(r.contains("processes (tick): unchanged, 2"))
    #expect(r.contains("s  tap: AudioDeviceStart → 0"))
    #expect(LiveDiagnostics.deviceName("Ann’s AirPods Pro") == "…’s AirPods Pro")
    #expect(LiveDiagnostics.deviceName("Bob's Headphones") == "…'s Headphones")
    #expect(LiveDiagnostics.deviceName("MacBook Pro Speakers") == "MacBook Pro Speakers")
  }

  @Test func aLongCallKeepsItsStartAndItsEnd() {
    let d = LiveDiagnostics()
    d.begin(["header"])
    for i in 0..<(LiveDiagnostics.maxLines * 2) { d.note("line \(i)") }
    let lines = d.report().split(separator: "\n")
    #expect(lines.count == LiveDiagnostics.maxLines)
    #expect(lines[0] == "header")
    #expect(lines.last?.hasSuffix("line \(LiveDiagnostics.maxLines * 2 - 1)") == true)
    // A new call starts over.
    d.begin(["again"])
    #expect(d.report().hasPrefix("again\n"))
  }
}
