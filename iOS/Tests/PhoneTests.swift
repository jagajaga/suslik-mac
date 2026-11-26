import Foundation
import Testing
import SuslikKit
@testable import Suslik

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

  @Test func theProcessStartIsBeforeNow() {
    let start = LaunchTiming.processStart
    #expect(start <= Date())
    #expect(Date().timeIntervalSince(start) < 600)
  }
}
