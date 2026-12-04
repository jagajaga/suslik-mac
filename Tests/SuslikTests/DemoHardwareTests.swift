import Foundation
import Testing
@testable import Suslik

/// Settings ▸ Advanced shows "Mac" (feature: settings.diagnostics). In the demo, and so in every screenshot and looks
/// run, it is an invented machine; signed in to a real server it is this Mac. (The demo switch is passed in: flipping
/// AppRun.demo here would change it under the demo suites running at the same time.)
@MainActor struct DemoHardwareTests {
  @Test func theDemoShowsAnInventedMacAndARealSessionShowsThisOne() {
    #expect(DiagnosticsReporter.macModel(demo: true) == DiagnosticsReporter.demoMacModel)

    let real = DiagnosticsReporter.macModel(demo: false)
    #expect(real != DiagnosticsReporter.demoMacModel, "a real install reads its own machine")
    let v = ProcessInfo.processInfo.operatingSystemVersion
    #expect(real.contains("macOS \(v.majorVersion).\(v.minorVersion)"))
  }
}
