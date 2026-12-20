// feature: asks.list
import AppKit
import CirclesCore
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// The Questions tab as drawn (design 07; suslik-mac#115's review): every word it marks for measuring (`.contrastProbe`)
/// reads at WCAG's 4.5:1 against what is behind it, in the light look and the dark, at the Mac's two detail widths, in
/// English and Russian; among them "Suslik wrote this from your calendar" (the green that read 2.25:1 on a light card)
/// and the calendar changes he has not seen, with "Seen all". `SUSLIK_SNAPSHOTS=DIR swift test --filter AsksLooksTests`
/// writes the pictures.
@MainActor @Suite(.serialized) struct AsksLooksTests {
  @Test(arguments: [("en", 391.0), ("ru", 391.0), ("en", 671.0), ("ru", 671.0)])
  func everyWordReads(lang: String, width: Double) async throws {
    let m = CirclesModel(backend: DemoBackend(wordDelay: 0, circlesLang: lang), device: ApproverDevice(service: "test", demo: true),
                         local: LocalWords(lang: lang))
    await m.loadState()
    await m.loadAsks()
    await m.loadCircles()
    await m.loadAskers()
    await m.loadSettings()
    #expect(m.openCards.contains { $0.showsSuggestion } && !m.changeQuestions.isEmpty, "\(lang): the demo's cards and calendar changes")
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let size = NSSize(width: width, height: 5200)
    for (look, name) in MemorySourceLooksTests.looks {
      let probe = ContrastProbe()
      let page = AsksPlace(model: m).padding(24).frame(width: width, alignment: .topLeading).frame(maxHeight: .infinity, alignment: .top)
        .environment(\.contrastProbe, probe)
      let rep = try #require(await Offscreen.draw(page, size: size, look: look, settle: 1.0))
      if let dir { try Offscreen.write(rep, "\(dir)/asks-\(lang)-\(Int(width))-\(name).png") }
      let picture = try #require(rep.cgImage)
      let k = CGFloat(rep.pixelsWide) / width
      let at = "\(lang) \(Int(width)) \(name)"
      for w in ["suggestion label", "suggestion", "digest question", "seen entry"] {
        #expect(probe.frames[w] != nil, "\(at): \(w) drawn")
      }
      var low: [String] = []
      for (what, r) in probe.visibleFrames where r.width > 2 && r.height > 2 && r.maxY < size.height && r.maxX <= width + 0.5 {
        let px = CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral
        let ratio = TextContrast.ratio(picture, px) ?? 0
        if ratio < 4.5 { low.append(String(format: "%@ %.2f", what, ratio)) }
      }
      #expect(low.isEmpty, "\(at): below 4.5:1: \(low.sorted())")
    }
  }
}
