// feature: askers.confirm
import AppKit
import CirclesCore
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// "Confirm it's {person}" as drawn (CIRCLES-RULES S8): the sheet at each of its steps (the first number to send, the
/// three to tap, a wrong tap, confirmed, and a key another asker has), at the detail widths and the Mac's own, light
/// and dark, in English and Russian. Every word drawn reads at 4.5:1 (AsksLooksTests' Ink finds them in the picture),
/// and the three numbers sit side by side inside the sheet, none cut. `SUSLIK_SNAPSHOTS=DIR swift test --filter
/// ConfirmPhoneLooksTests` writes the pictures.
@MainActor @Suite(.serialized) struct ConfirmPhoneLooksTests {
  static let priya = "as_PRIYAAAA"

  @Test(arguments: [("en", 391.0), ("ru", 391.0), ("en", 671.0), ("ru", 671.0), ("en", 480.0), ("ru", 480.0)])
  func everyStepReads(lang: String, width: Double) async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let m = CirclesModel(backend: DemoBackend(wordDelay: 0, circlesLang: lang), device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: lang))
    await m.loadState(); await m.loadAsks(); await m.loadCircles(); await m.loadAskers(); await m.loadSettings()
    let people = m.askersAnswer?["people"]?.array ?? []
    func device(_ id: String) throws -> (String, String) {
      let d = try #require(people.first { $0["id"]?.string == id }?["devices"]?.array?.first)
      return (try #require(d["cred_sha256"]?.string), try #require(d["cred_pub"]?.string))
    }
    let (h, pub) = try device("pe_PRIYAAAA"), (danaH, danaPub) = try device("pe_DANAAAAA")
    let p = try #require(m.confirmPhone(asker: Self.priya, cred: h, pub: pub))
    let mine = ConfirmRequest(asker: Self.priya, cred: h, pub: pub)

    func check(_ name: String, _ request: ConfirmRequest, numbers: Bool = false) async throws {
      for (look, shade) in MemorySourceLooksTests.looks {
        let at = "\(lang) \(Int(width)) \(name) \(shade)"
        let probe = ContrastProbe(), buttons = ContrastProbe()
        let sheet = ConfirmPhoneSheet(model: m, request: request, width: width) {}
          .environment(\.contrastProbe, probe).environment(\.layoutProbe, buttons)
        let rep = try await AsksLooksTests.draw(sheet, width: width, look: look)
        if let dir { try Offscreen.write(rep, "\(dir)/confirm-\(lang)-\(Int(width))-\(name)-\(shade).png") }
        let picture = try #require(rep.cgImage)
        let k = CGFloat(rep.pixelsWide) / width
        func px(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral }
        let words = AsksLooksTests.Ink.words(picture, leavingOut: buttons.frames.values.map { px($0.insetBy(dx: -2, dy: -2)) }, scale: k)
        #expect(words.count >= 10, "\(at): words found in the picture: \(words.count)")
        var low: [String] = []
        let marked = probe.visibleFrames.compactMap { f in f.value.width > 2 && f.value.height > 2 ? (f.key, px(f.value)) : nil }
        // the rows' symbols (MemoryRow's own, beside their words, and hidden from VoiceOver) are not words: what is
        // left of the rows' titles is left out
        let titles = probe.frames.filter { $0.key.hasSuffix(" title") }.values.map(\.minX).min() ?? 0
        let found = words.filter { $0.maxX / k > titles - 2 }.map { ("word at \(Int($0.minX / k)),\(Int($0.minY / k)) \(Int($0.width / k))x\(Int($0.height / k))", $0) }
        for (what, r) in marked + found {
          guard r.maxY <= CGFloat(rep.pixelsHigh), r.maxX <= CGFloat(rep.pixelsWide) else { continue }
          let ratio = TextContrast.ratio(picture, r) ?? 0
          if ratio < 4.5 { low.append(String(format: "%@ %.2f", what, ratio)) }
        }
        #expect(low.isEmpty, "\(at): below 4.5:1: \(low.sorted())")
        // nothing drawn past the sheet's sides
        for (what, f) in buttons.frames { #expect(f.minX >= 0 && f.maxX <= width + 0.5, "\(at): \(what) \(f)") }
        if numbers {
          let three = buttons.frames.filter { $0.key.hasPrefix("confirm number ") }.values.sorted { $0.minX < $1.minX }
          #expect(three.count == 3, "\(at): the three numbers drawn")
          #expect(Set(three.map { Int($0.midY) }).count == 1, "\(at): side by side, one row: \(three)")
          for (a, b) in zip(three, three.dropFirst()) { #expect(a.maxX < b.minX, "\(at): apart: \(a) \(b)") }
        }
      }
    }

    #expect(m.confirmStep(p) == .send)
    try await check("1-send", mine)
    #expect(await m.sendNumber(p))
    try await check("2-choose", mine, numbers: true)
    let n = try #require(ConfirmNumber.nonce(m.ledger, p)), real = try Asker.confirmationCode(credPub: pub, askerID: Self.priya, nonce: n)
    let wrong = try #require(m.confirmChoices(p).first { $0 != real })
    #expect(await m.tapNumber(p, nonce: n, wrong) == .missed)
    try await check("3-missed", mine)
    #expect(await m.sendNumber(p))
    let n2 = try #require(ConfirmNumber.nonce(m.ledger, p))
    let right = try Asker.confirmationCode(credPub: pub, askerID: Self.priya, nonce: n2)
    #expect(await m.tapNumber(p, nonce: n2, right) == .confirmed)
    try await check("4-confirmed", mine)
    // Dana's key named under Priya's invite: a plain line, nothing to tap
    try await check("5-taken", ConfirmRequest(asker: Self.priya, cred: danaH, pub: danaPub))
  }
}
