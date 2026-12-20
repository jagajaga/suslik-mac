// feature: circles.edit
import AppKit
import CirclesCore
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// A circle marked Blocked and one that shares nothing yet, as drawn on Settings ▸ Circles (the list, and each circle's
/// form), on the Mac's two detail widths, light and dark, in English and Russian: the Blocked note is there only on the
/// Blocked circle, the calm "Shares nothing yet" only on the other, and every line of them reads at 4.5:1.
/// `SUSLIK_SNAPSHOTS=DIR swift test --filter CirclesBlockedLooksTests` writes the pictures.
@MainActor @Suite(.serialized) struct CirclesBlockedLooksTests {
  @Test(arguments: [("en", 391.0), ("ru", 391.0), ("en", 671.0), ("ru", 671.0)])
  func blockedAndEmptyCirclesRead(lang: String, width: Double) async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let m = CirclesModel(backend: DemoBackend(wordDelay: 0, circlesLang: lang), device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: lang))
    await m.loadState()
    await m.loadCircles()
    await m.loadAskers()
    await m.loadSettings()
    var blocked = try #require(m.ledger.policy("tc_WORKAAAA"))
    blocked.blocked = true
    await m.saveCircle("tc_WORKAAAA", name: nil, urgent: nil, policy: blocked, members: nil)
    let empty = try #require(await m.createCircle(name: lang == "ru" ? "Книжный клуб" : "Book club", urgent: false, policy: .init(), members: []))
    #expect(m.ledger.policy("tc_WORKAAAA")?.blocked == true && m.ledger.policy(empty)?.sharesNothing == true)
    let pages: [(String, CirclesRoute, want: Set<String>, not: Set<String>)] = [
      ("list", .home, [], []),
      ("blocked", .circle("tc_WORKAAAA"), ["circle blocks"], ["circle blocked hint"]),
      ("empty", .circle(empty), ["circle blocked hint"], ["circle blocks"]),
      // someone in the Blocked circle: their page says they get nothing from any circle
      ("person", .person("pe_MARCOAAA"), [], []),
    ]
    for (name, route, want, not) in pages {
      for (look, shade) in MemorySourceLooksTests.looks {
        let at = "\(lang) \(Int(width)) \(name) \(shade)"
        let probe = ContrastProbe()
        let page = CirclesPlace(model: m, route: route, open: { _ in }, back: {}).padding(24).environment(\.contrastProbe, probe)
        let rep = try await AsksLooksTests.draw(page, width: width, look: look)
        if let dir { try Offscreen.write(rep, "\(dir)/circles-blocked-\(lang)-\(Int(width))-\(name)-\(shade).png") }
        let picture = try #require(rep.cgImage)
        let k = CGFloat(rep.pixelsWide) / width
        for w in want { #expect(probe.frames[w] != nil, "\(at): \(w) drawn") }
        for w in not { #expect(probe.frames[w] == nil, "\(at): \(w) not drawn") }
        // no automatic-answer switches on a Blocked circle: it answers nothing by itself
        #expect(probe.frames.keys.contains { $0.hasPrefix("auto line") } == (name == "empty"), "\(at): \(probe.frames.keys.sorted())")
        var low: [String] = []
        for (what, f) in probe.visibleFrames where f.width > 2 && f.height > 2 {
          let r = CGRect(x: f.minX * k, y: f.minY * k, width: f.width * k, height: f.height * k).integral
          guard r.maxY <= CGFloat(rep.pixelsHigh), r.maxX <= CGFloat(rep.pixelsWide) else { continue }
          if let ratio = TextContrast.ratio(picture, r), ratio < 4.5 { low.append(String(format: "%@ %.2f", what, ratio)) }
        }
        #expect(low.isEmpty, "\(at): below 4.5:1: \(low.sorted())")
      }
    }
  }
}
