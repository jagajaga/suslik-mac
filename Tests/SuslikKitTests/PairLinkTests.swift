import Foundation
import Testing
@testable import SuslikKit

@Suite struct PairLinkTests {
  @Test func readsTheContractsLink() throws {
    let l = try #require(PairLink(string: "suslik://pair?server=https%3A%2F%2F203-0-113-7.sslip.io&code=K7M2QX9P"))
    #expect(l.server == "https://203-0-113-7.sslip.io"); #expect(l.code == "K7M2QX9P"); #expect(l.host == "203-0-113-7.sslip.io")
  }
  @Test func pastedLinksAreForgiven() {
    #expect(PairLink(string: "  SUSLIK://Pair?code=k7m2qx9p&server=https%3A%2F%2Fsuslik.tail1.ts.net%2F\n")?.code == "K7M2QX9P")
    #expect(PairLink(string: "suslik://pair?server=https%3A%2F%2Fx.example.com%2Fsub&code=K7M2QX9P&utm=1")?.server == "https://x.example.com/sub")
    #expect(PairLink(string: "https://suslik.tail1.ts.net/pair?code=k7m2-qx9p")?.server == "https://suslik.tail1.ts.net")
  }
  @Test func refusesAnythingElse() {
    for bad in ["suslik://pair?server=http%3A%2F%2Fx.example.com&code=K7M2QX9P",   // not https
                "suslik://pair?server=https%3A%2F%2Fx.example.com",                  // no code
                "suslik://pair?code=K7M2QX9P",                                       // no server
                "suslik://pair?server=https%3A%2F%2Fx.example.com&code=K7M2QX9",     // 7 chars
                "suslik://pair?server=https%3A%2F%2Fx.example.com&code=K7M2QX9P1",   // 9 chars
                "suslik://pair?server=https%3A%2F%2Fx.example.com&code=K7M2QX0P",    // 0 is not in the alphabet
                "suslik://pair?server=https%3A%2F%2Fx.example.com&code=K7M2QXIP",    // nor I, L, O
                "http://x.example.com/pair?code=K7M2QX9P",                           // landing link not https
                "suslik://pair?server=https%3A%2F%2Fx.example.com%3Fa%3D1&code=K7M2QX9P", // query in the server
                "suslik://chat/1", "https://x.example.com", ""] {
      #expect(PairLink(string: bad) == nil, "\(bad)")
    }
  }
  @Test func refusesControlCharactersAroundTheCode() {
    for tail in ["%0A", "%09", "%0D%0A", "%00"] {
      #expect(PairLink(string: "suslik://pair?server=https%3A%2F%2Fx.example.com&code=K7M2QX9P\(tail)") == nil, "\(tail)")
    }
    #expect(PairLink(server: "https://x.example.com", code: "K7M2QX9P\n") == nil)
    #expect(PairLink(server: "https://x.example.com", code: "K7M2QX9P\t") == nil)
    #expect(PairLink(server: "https://x.example.com", code: "\nK7M2QX9P") == nil)
  }
  @Test func roundTrips() throws {
    let l = try #require(PairLink(server: "https://suslik.tail1.ts.net", code: "K7M2QX9P"))
    #expect(PairLink(string: l.url.absoluteString) == l); #expect(PairLink(string: l.landingURL.absoluteString) == l)
    #expect(l.landingURL.absoluteString == "https://suslik.tail1.ts.net/pair?code=K7M2QX9P")
  }
  @Test func isNotADeepLink() { #expect(DeepLink(string: "suslik://pair?server=https%3A%2F%2Fa.example.com&code=K7M2QX9P") == nil) }
}
