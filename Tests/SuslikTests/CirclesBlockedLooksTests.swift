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
/// Blocked circle, the calm "Shares nothing yet" only on the other, and every line of them reads at 4.5:1. A sharing
/// circle saved in the old form shows the registry's levels and parts and says it was saved in the old form; someone on
/// Blocked and on another list too shows as blocked on the list, on their page (their "Share more" held) and in the other
/// circle's form.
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
    await m.saveCircle("tc_WORKAAAA", name: nil, urgent: nil, policy: blocked.signed, members: nil)
    let empty = try #require(await m.createCircle(name: lang == "ru" ? "Книжный клуб" : "Book club", urgent: false, policy: .init(), members: []))
    #expect(m.ledger.policy("tc_WORKAAAA")?.blocked == true && m.ledger.policy(empty)?.sharesNothing == true)
    // one an older build saved in the old form with nothing on: it blocks, and says why
    let old = try #require(await m.createCircle(name: lang == "ru" ? "Соседи" : "Neighbours", urgent: false, policy: .init(), members: []))
    try await Self.oldEmpty(m, old)
    #expect(m.ledger.policy(old).map { $0.blocked && $0.oldBlock } == true)
    // Dana: on Close friends and, signed by another app, on Blocked Work too; with a "Share more" of her own
    try await Self.byHand(m, "circle.members", "members:tc_WORKAAAA", ["circle": "tc_WORKAAAA", "people": ["pe_MARCOAAA", "pe_SAMOAAAA", "pe_DANAAAAA"]],
                          "api/v1/trust-circles/tc_WORKAAAA/members")
    let widen: Value = ["person": "pe_DANAAAAA", "intent": "whereabouts", "contour": .null, "precision": "city", "from_ask": .null, "once": false, "void": false]
    _ = await m.signed(op: "policy.widen", leaves: [m.leaf("release", "policy.widen", "widen:pe_DANAAAAA:whereabouts", widen)], path: "api/v1/circles/changes",
                       target: "widen:pe_DANAAAAA:whereabouts", reason: "")
    #expect(m.ledger.lists(of: "pe_DANAAAAA") == ["tc_CLOSEAAA", "tc_WORKAAAA"] && m.ledger.blocking("pe_DANAAAAA") == ["tc_WORKAAAA"])
    #expect(m.ledger.widenings("pe_DANAAAAA").count == 1)
    // her row in Close friends' form, and the form's list: she stays on Blocked's list, whoever else has her
    #expect(CircleDraft(model: m, id: "tc_WORKAAAA").members == ["pe_MARCOAAA", "pe_SAMOAAAA", "pe_DANAAAAA"])
    let pages: [(String, CirclesRoute, want: Set<String>, not: Set<String>)] = [
      ("list", .home, ["asker row blocked title", "asker row blocked detail"], []),
      // "Tell me right away" does nothing on a Blocked circle: not there
      ("blocked", .circle("tc_WORKAAAA"), ["circle blocks"], ["circle blocked hint", "circle urgent", "circle blocks old"]),
      ("old", .circle(old), ["circle blocks old"], ["circle blocks", "circle blocked hint", "circle urgent"]),
      ("empty", .circle(empty), ["circle blocked hint", "circle urgent"], ["circle blocks", "circle blocks old", "part level"]),
      // a sharing circle saved in the old form: its levels and parts as the registry's form reads them; Dana blocked by Work
      ("sharing", .circle("tc_CLOSEAAA"), ["circle blocked hint", "part level", "member also"], ["circle blocks", "circle blocks old"]),
      // someone in the Blocked circle: their page says they get nothing from any circle
      ("person", .person("pe_MARCOAAA"), ["person blocked"], ["person gets", "person also"]),
      // on two lists, one Blocked: nothing from any circle, why, and her "Share more" held
      ("two-lists", .person("pe_DANAAAAA"), ["person blocked", "person also", "widening row held tags"], ["person gets", "widening row title"]),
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
        if case .circle(let c) = route {
          #expect(probe.frames.keys.contains { $0.hasPrefix("auto line") } == (m.ledger.policy(c)?.blocked != true), "\(at): \(probe.frames.keys.sorted())")
        }
        Self.readable(probe, rep, picture, k, at)
      }
    }
  }

  /// What Save signs for a Blocked circle, as the form shows it before the confirmation, which says the same line:
  /// Blocked ticked (the Blocked note, nothing of a block ending), Blocked unticked, and someone taken off a Blocked
  /// circle (each: "No longer Blocked: … get what their circles share again", the confirmation's very words).
  @Test(arguments: [("en", 391.0), ("ru", 391.0), ("en", 671.0), ("ru", 671.0)])
  func whatSaveDoesToABlockReads(lang: String, width: Double) async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let m = CirclesModel(backend: DemoBackend(wordDelay: 0, circlesLang: lang), device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: lang))
    await m.loadState()
    await m.loadCircles()
    await m.loadAskers()
    await m.loadSettings()
    let sharing = CircleDraft(model: m, id: "tc_WORKAAAA")
    var on = sharing
    on.policy.blocked = true
    // automatic answers go with Blocked ticked, before it is saved
    #expect(!CircleEditor.showsAuto(sharing, on) && CircleEditor.showsAuto(sharing, sharing))
    let blocks = lang == "ru" ? "Блокирует: 2\u{00A0}человека ничего не получат ни от одного круга: Marco Rossi, Sam Okafor"
      : "Blocked: 2\u{00A0}people will get nothing from any circle: Marco Rossi, Sam Okafor"
    #expect(m.blockLines(on.changes(m, id: "tc_WORKAAAA", was: sharing.policy)) == [blocks])
    // marking it, before Save: drawn while nobody on it is blocked yet
    try await Self.sheets(m, [("sheet-on", on, sharing, nil)], lang: lang, width: width)
    await m.saveCircle("tc_WORKAAAA", name: nil, urgent: nil, policy: on.policy.signed, members: nil)
    let blocked = CircleDraft(model: m, id: "tc_WORKAAAA")
    #expect(blocked.policy.blocked)
    var off = blocked, out = blocked
    off.policy.blocked = false
    out.members.removeAll { $0 == "pe_MARCOAAA" }
    let names = lang == "ru" ? "2\u{00A0}человека снова получают от своих кругов то, чем они делятся: Marco Rossi, Sam Okafor"
      : "2\u{00A0}people get what their circles share again: Marco Rossi, Sam Okafor"
    // off a Blocked circle and on no other: they get nothing, and their questions wait
    let one = lang == "ru" ? "1\u{00A0}человек ни в одном круге — ничего не получает, а вопросы ждут, пока вы не выберете круг: Marco Rossi"
      : "1\u{00A0}person in no circle gets nothing, and their questions wait until you choose a circle: Marco Rossi"
    let title = lang == "ru" ? "Больше не блокирует" : "No longer Blocked"
    try await Self.sheets(m, [("sheet-off", off, blocked, "\(title): \(names)"), ("sheet-remove", out, blocked, "\(title): \(one)")], lang: lang, width: width)
  }

  /// Each draft's form for Work as drawn, light and dark: what it says Save does to a block.
  static func sheets(_ m: CirclesModel, _ sheets: [(String, CircleDraft, was: CircleDraft, line: String?)], lang: String, width: Double) async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    for (name, d, was, line) in sheets {
      #expect(m.unblockLine(d.changes(m, id: "tc_WORKAAAA", was: was.policy)) == line, "\(lang) \(name)")
      for (look, shade) in MemorySourceLooksTests.looks {
        let at = "\(lang) \(Int(width)) \(name) \(shade)"
        let probe = ContrastProbe()
        let page = VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
          CircleFields(model: m, draft: .constant(d), was: was.policy, id: "tc_WORKAAAA")
        }.padding(24).environment(\.contrastProbe, probe)
        let rep = try await AsksLooksTests.draw(page, width: width, look: look)
        if let dir { try Offscreen.write(rep, "\(dir)/circles-blocked-\(lang)-\(Int(width))-\(name)-\(shade).png") }
        let picture = try #require(rep.cgImage)
        #expect((probe.frames["circle unblocked"] != nil) == (line != nil), "\(at): \(probe.frames.keys.sorted())")
        #expect((probe.frames["circle blocks"] != nil) == d.policy.blocked && (probe.frames["circle urgent"] == nil) == d.policy.blocked, "\(at)")
        // marked Blocked: whom it blocks, by name, before Save
        #expect((probe.frames["circle blocking"] != nil) == (name == "sheet-on"), "\(at): \(probe.frames.keys.sorted())")
        #expect(probe.frames["policy refused"] == nil, "\(at)")
        Self.readable(probe, rep, picture, CGFloat(rep.pixelsWide) / width, at)
      }
    }
  }

  /// A Save that would free someone he has no signed name for cannot be pressed, and the form says why (the gate would
  /// refuse it: a block that ends grants to whom it frees); taking off only someone named can.
  @Test func aSaveThatFreesSomeoneUnnamedCannotBePressed() async throws {
    let m = CirclesModel(backend: DemoBackend(wordDelay: 0, circlesLang: "en"), device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: "en"))
    await m.loadState()
    await m.loadCircles()
    await m.loadAskers()
    var on = CircleDraft(model: m, id: "tc_WORKAAAA")
    on.policy.blocked = true
    await m.saveCircle("tc_WORKAAAA", name: nil, urgent: nil, policy: on.policy.signed, members: nil)
    try await Self.byHand(m, "circle.members", "members:tc_WORKAAAA", ["circle": "tc_WORKAAAA", "people": ["pe_MARCOAAA", "pe_SAMOAAAA", "pe_GHOSTAAA"]],
                          "api/v1/trust-circles/tc_WORKAAAA/members")
    let blocked = CircleDraft(model: m, id: "tc_WORKAAAA")
    #expect(blocked.policy.blocked && m.ledger.list("tc_WORKAAAA").contains("pe_GHOSTAAA"))
    var off = blocked, marco = blocked
    off.policy.blocked = false
    marco.members.removeAll { $0 == "pe_MARCOAAA" }
    #expect(!CircleEditor.savable(m, off, base: blocked, id: "tc_WORKAAAA"))
    #expect(CircleEditor.savable(m, marco, base: blocked, id: "tc_WORKAAAA"))
    let probe = ContrastProbe()
    let page = VStack(alignment: .leading) { CircleFields(model: m, draft: .constant(off), was: blocked.policy, id: "tc_WORKAAAA") }
      .padding(24).environment(\.contrastProbe, probe)
    _ = try await AsksLooksTests.draw(page, width: 391, look: MemorySourceLooksTests.looks[0].0)
    #expect(probe.frames["policy refused"] != nil, "\(probe.frames.keys.sorted())")
  }

  /// Every probed line reads at 4.5:1 or better.
  static func readable(_ probe: ContrastProbe, _ rep: NSBitmapImageRep, _ picture: CGImage, _ k: CGFloat, _ at: String) {
    var low: [String] = []
    for (what, f) in probe.visibleFrames where f.width > 2 && f.height > 2 {
      let r = CGRect(x: f.minX * k, y: f.minY * k, width: f.width * k, height: f.height * k).integral
      guard r.maxY <= CGFloat(rep.pixelsHigh), r.maxX <= CGFloat(rep.pixelsWide) else { continue }
      if let ratio = TextContrast.ratio(picture, r), ratio < 4.5 { low.append(String(format: "%@ %.2f", what, ratio)) }
    }
    #expect(low.isEmpty, "\(at): below 4.5:1: \(low.sorted())")
  }

  /// [circle]'s policy as an older build signed it: the old form, nothing on (this app's gate refuses it now).
  static func oldEmpty(_ m: CirclesModel, _ circle: String) async throws {
    try await byHand(m, "policy.set", "policy:\(circle)", ["circle": .text(circle), "contours": [], "intents": [:], "trip_lead_days": 3, "quotes_auto": false],
                     "api/v1/trust-circles/\(circle)/policy")
  }

  /// One change signed as another device or an older build did, past this app's gate, and sent with PUT to [path].
  static func byHand(_ m: CirclesModel, _ op: String, _ obj: String, _ body: Value, _ path: String) async throws {
    let s = try m.device.signer(reason: "")
    let env = Envelope.make(op: op, key: s.keyID, ctr: m.device.nextCounter(floor: m.counterFloor), heads: m.ledger.heads, ts: m.now())
    let wire = try await Envelope.sign(env: env, leaves: [m.leaf("release", op, obj, body)], signer: s).wire
    _ = try await m.backend.sectionsData("PUT", path, query: [], body: wire.jsonData)
    await m.loadCircles()
  }
}
