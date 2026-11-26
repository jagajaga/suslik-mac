import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

extension AppModel {
  /// A model that pairs through [pairer] and opens demo stores, touching nothing on disk or in the Keychain.
  static func forTests(pairer: @escaping @Sendable (PairLink, String) async throws -> Session) -> AppModel {
    let m = AppModel(testing: ())
    m.pairer = pairer
    m.backendFor = { _ in DemoBackend(wordDelay: 0) }
    return m
  }

  static func forTests(signedInTo server: String) -> AppModel {
    let m = forTests(pairer: { _, _ in throw PairError.invalid })
    m.open(Session(server: server, token: "t", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persistOutbox: false)
    return m
  }
}

final class CallCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var n = 0
  func bump() { lock.lock(); n += 1; lock.unlock() }
  var count: Int { lock.lock(); defer { lock.unlock() }; return n }
}

@MainActor @Suite struct PairFlowTests {
  @Test func aPairLinkAlwaysAsksFirst() async {
    let called = CallCounter()
    let m = AppModel.forTests(pairer: { _, _ in called.bump(); return Session(server: "https://a.example.com", token: "t", ownerName: "A", botName: "B") })
    m.receive(PairLink(string: "suslik://pair?server=https%3A%2F%2Fa.example.com&code=K7M2QX9P")!)
    #expect(m.pendingPair?.host == "a.example.com"); #expect(called.count == 0); #expect(m.store == nil)
    await m.confirmPair()
    #expect(called.count == 1); #expect(m.store != nil); #expect(m.pendingPair == nil)
  }
  @Test func aPairLinkWhileSignedInNamesBothServers() async throws {
    let m = AppModel.forTests(signedInTo: "https://old.example.com")
    m.receive(PairLink(string: "suslik://pair?server=https%3A%2F%2Fnew.example.com&code=K7M2QX9P")!)
    let text = PairWords.message(for: try #require(m.pendingPair), current: m.store?.session.server)
    #expect(text.contains("new.example.com")); #expect(text.contains("old.example.com"))
  }
  @Test func expiredCodeSaysWhatToDo() async {
    let m = AppModel.forTests(pairer: { _, _ in throw PairError.invalid })
    m.receive(PairLink(string: "suslik://pair?server=https%3A%2F%2Fa.example.com&code=K7M2QX9P")!)
    await m.confirmPair()
    #expect(m.error == String(localized: "This setup link has expired or was already used. Show a new code in Suslik on a device that is signed in (Settings ▸ Devices ▸ Connect a Device)."))
  }
  @Test func everyRouteGoesThroughTheSheet() throws {
    // Guard: `pairer(` / `.pair(code:` is called only from SuslikApp.swift (the default pairer and AppModel.pair), and
    // `pair(with:`, which pairs without asking, only from AppModel.confirmPair (after the sheet's yes) and from
    // SetupDoneState.signInSelf (this Mac's own setup, where the user already said yes). Per call, by enclosing function.
    var lowLevel: [String] = [], direct: [String] = []
    for f in try SelectionSummaryGuardTests.swiftFiles() {
      let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
      for (i, l) in lines.enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        if code.contains(".pair(code:") || code.contains("pairer(") { lowLevel.append(f.lastPathComponent) }
        if code.contains("pair(with:"), !code.contains("func pair(with:") {
          let fn = lines[..<i].last { $0.contains("func ") }.map { $0.components(separatedBy: "func ").last!.components(separatedBy: "(").first! } ?? "?"
          direct.append("\(f.lastPathComponent):\(fn)")
        }
      }
    }
    #expect(Set(lowLevel) == ["SuslikApp.swift"], "\(lowLevel)")
    #expect(direct.sorted() == ["SetupDoneView.swift:signInSelf", "SuslikApp.swift:confirmPair"], "pair(with:) skips the sheet: \(direct)")
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter PairFlowTests`: the confirmation, signed out and signed in, at the
  /// window's narrowest and the default size, light and dark. Without the variable it checks the host is drawn.
  @Test func sheetPictures() async throws {
    let link = PairLink(string: "suslik://pair?server=https%3A%2F%2Fnew.example.com&code=K7M2QX9P")!
    let out = AppModel.forTests(pairer: { _, _ in throw PairError.invalid })
    out.receive(link)
    let inn = AppModel.forTests(signedInTo: "https://old.example.com")
    inn.receive(link)
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for size in [NSSize(width: 720, height: 480), NSSize(width: 1180, height: 780)] {
        for (model, who) in [(out, "signed-out"), (inn, "signed-in")] {
          let rep = try #require(await Offscreen.draw(PairConfirmSheet(model: model), size: size, look: look, settle: 0.3))
          if dir == nil { #expect(Offscreen.ink(rep, in: CGRect(x: size.width / 2 - 200, y: size.height / 2 - 80, width: 400, height: 160)) > 0.01, "\(who) \(name)") }
          if let dir { try Offscreen.write(rep, "\(dir)/pair-\(who)-\(Int(size.width))-\(name).png") }
        }
      }
    }
  }
}
