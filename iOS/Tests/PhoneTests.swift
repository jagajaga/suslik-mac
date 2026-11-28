import Foundation
import Testing
import SuslikKit
@testable import Suslik
import SuslikUI

/// The iPhone app's own logic: what a link opened from outside does, and the launch options the captures use.
@MainActor @Suite struct PhoneTests {
  @Test func aPairingLinkAsksFirst() {
    let m = PhoneModel()
    m.handle(URL(string: "suslik://pair?server=https%3A%2F%2Fexample.com&code=ABCD2345")!)
    #expect(m.pendingPair?.server == "https://example.com")
    #expect(m.pendingPair?.code == "ABCD2345")
    // Nothing is signed in by the link itself.
    #expect(m.signingIn == false)
  }

  @Test func theLandingLinkToo() {
    let m = PhoneModel()
    m.handle(URL(string: "https://example.com/pair?code=ABCD2345")!)
    #expect(m.pendingPair?.host == "example.com")
  }

  @Test func otherLinksAreIgnored() {
    let m = PhoneModel()
    m.handle(URL(string: "https://example.com/somewhere")!)
    #expect(m.pendingPair == nil)
  }

  /// A workspace file tapped in a reply (feature: notes, deeplinks): downloaded through the gateway into the cache and
  /// shown in Quick Look (a CSV as its table), never handed to the system.
  @Test func aWorkspaceFileLinkOpensItsPreview() async throws {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    var system: [URL] = []
    let kept = Platform.openInSystem
    Platform.openInSystem = { system.append($0) }
    defer { Platform.openInSystem = kept }
    Platform.open(URL(string: "suslik://workspace/research/supplier-calls.csv")!)
    for _ in 0..<100 where m.preview == nil { try await Task.sleep(for: .milliseconds(20)) }
    let file = try #require(m.preview)
    #expect(file.lastPathComponent == "supplier-calls.csv")
    #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("date,supplier"))
    #expect(system.isEmpty && m.openProblem == nil)
    // A chat link opens the chat; a gone file says so.
    Platform.open(URL(string: "suslik://chat/101")!)
    #expect(m.chatRequest == 101)
    m.preview = nil
    m.handle(URL(string: "suslik://workspace/research/supplier-intros-2030-05-07.md")!)
    for _ in 0..<100 where m.openProblem == nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(m.openProblem?.contains("no longer") == true && m.preview == nil)
  }

  @Test func theProcessStartIsBeforeNow() {
    let start = LaunchTiming.processStart
    #expect(start <= Date())
    #expect(Date().timeIntervalSince(start) < 600)
  }
}
