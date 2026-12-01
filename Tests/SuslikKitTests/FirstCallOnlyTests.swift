import Foundation
import Testing
@testable import SuslikKit

/// The Live socket's pong handler can be called twice; resuming its continuation twice crashed the app (2.1.117).
struct FirstCallOnlyTests {
  @Test func onlyTheFirstClaimWins() {
    let once = FirstCallOnly()
    #expect(once.claim())
    #expect(!once.claim())
    #expect(!once.claim())
  }

  @Test func aHandlerCalledTwiceResumesOnce() async throws {
    let once = FirstCallOnly()
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
      let handler: @Sendable (Error?) -> Void = { e in
        guard once.claim() else { return }
        if let e { c.resume(throwing: e) } else { c.resume() }
      }
      handler(nil)
      handler(URLError(.cancelled))
    }
  }

  @Test func concurrentClaimsLetExactlyOneThrough() async {
    let once = FirstCallOnly()
    let wins = await withTaskGroup(of: Bool.self) { g in
      for _ in 0..<64 { g.addTask { once.claim() } }
      var n = 0
      for await w in g where w { n += 1 }
      return n
    }
    #expect(wins == 1)
  }
}
