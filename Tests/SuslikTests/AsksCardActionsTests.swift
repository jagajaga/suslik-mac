import AppKit
import CirclesCore
import Foundation
import SwiftUI
import Testing
@testable import SuslikKit
import SuslikUI
@testable import Suslik

/// A card's buttons on the Mac, as drawn in the Asks page at the window's two looks widths, in Russian and English:
/// they read Send, Edit, Decline, then a card's own (release, lift, the parts it can answer), then Take back, on every
/// line they wrap to (at 900x640 in Russian "Отклонить" wrapped alone under a ⋯ pinned right, 15 Dec 2026), and the
/// buttons on one line are one height, their bezels to the pixel (⋯ was 1 pt taller than Edit and Deny).
@MainActor @Suite(.serialized) struct AsksCardActionsTests {
  static let order = ["send", "edit", "deny", "release", "lift", "parts", "undo"]

  /// The detail column's width in the 900x640 and 1180x780 windows (AsksDetail pads it by 24).
  @Test(arguments: [("ru", 391.0), ("ru", 671.0), ("en", 391.0), ("en", 671.0)])
  func aCardsButtonsReadInOrderAndAreOneHeight(lang: String, width: Double) async throws {
    let m = CirclesModel(backend: DemoBackend(wordDelay: 0, circlesLang: lang), device: ApproverDevice(service: "test", demo: true),
                         local: LocalWords(lang: lang))
    await m.loadState()
    await m.loadAsks()
    await m.loadCircles()
    await m.loadAskers()
    await m.loadSettings()
    let asks = m.openCards.map(\.ask)
    #expect(!asks.isEmpty, "\(lang): the demo's cards")
    let probe = ContrastProbe()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 4000), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    defer { window.close() }
    let host = NSHostingView(rootView: AsksPlace(model: m).padding(24).frame(width: width, alignment: .topLeading)
      .frame(maxHeight: .infinity, alignment: .top).environment(\.layoutProbe, probe))
    window.contentView = host
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    await SectionListRowTests.until { asks.allSatisfy { probe.frames["\($0) deny"] != nil } }
    try? await Task.sleep(for: .milliseconds(300))
    // as the window server composes the window (bezels are drawn there, not in the view's own drawing): only in a
    // screen session (scripts/screen-session.sh); a run outside one (over ssh, CI's daemon) gets no picture and checks
    // the laid-out frames alone, which do not show a bezel drawn 1 pt short inside its frame
    let picture = WindowPicture.of([window.windowNumber]).map { NSBitmapImageRep(cgImage: $0) }
    let scale = CGFloat(picture?.pixelsWide ?? 0) / width
    var checked = 0, measured = 0
    for ask in asks {
      let at = "\(lang) at \(Int(width)), \(ask)"
      let items = Self.order.compactMap { k in probe.frames["\(ask) \(k)"].map { (k, $0) } }
      guard items.count >= 2 else { continue }
      checked += 1
      // reading order: each after the one before, on its line or a later one
      for (a, b) in zip(items, items.dropFirst()) {
        if abs(a.1.minY - b.1.minY) < 0.5 {
          #expect(b.1.minX >= a.1.maxX - 0.5, "\(at): \(b.0) \(b.1) before \(a.0) \(a.1) on one line")
        } else {
          #expect(b.1.minY >= a.1.maxY - 0.5, "\(at): \(b.0) \(b.1) above \(a.0) \(a.1)")
        }
      }
      // ⋯ on the last line
      if let more = items.last, more.0 == "more" {
        #expect(items.allSatisfy { $0.1.minY <= more.1.minY + 0.5 }, "\(at): a button under ⋯: \(items.map { "\($0.0) \($0.1)" })")
      }
      // one height on each line: the laid-out frames, and the bezels as drawn
      let lines = Dictionary(grouping: items) { Int($0.1.minY.rounded()) }
      for (_, line) in lines where line.count > 1 {
        let frames = line.map { "\($0.0) \(Int($0.1.height * 10))" }
        #expect(Set(line.map { Int(($0.1.height * 2).rounded()) }).count == 1, "\(at): frame heights (x10) \(frames)")
        if let picture {
          let drawn: [(String, Int)] = line.map { ($0.0, Self.bezelHeight(picture, $0.1, scale: scale)) }
          measured += 1
          let shown = drawn.map { "\($0.0) \($0.1)" }
          #expect(drawn.allSatisfy { $0.1 > 0 }, "\(at): no bezel found: \(shown)")
          #expect(Set(drawn.map { $0.1 }).count == 1, "\(at): drawn heights (px) \(shown)")
        }
      }
    }
    #expect(checked >= 2, "\(lang) at \(Int(width)): cards with buttons laid out: \(checked) of \(asks.count)")
    if picture != nil { #expect(measured >= 2, "\(lang) at \(Int(width)): lines of buttons measured as drawn: \(measured)") }
    // what a green run measured: the bezels only in a screen session (scripts/screen-session.sh), the frames everywhere
    print("AsksCardActionsTests \(lang) at \(Int(width)): \(checked) cards, \(measured) lines of buttons measured as drawn")
  }

  /// The demo's desk-core, with an old decision beside Dana's open ask as the server leaves one there: taken back by
  /// himself ("undone"), or refused on its way because the card had changed ("changed", which has no line).
  final class CameBack: SectionsBackend, DemoCirclesGenesis, Sendable {
    let demo = DemoBackend(wordDelay: 0, circlesLang: "en")
    static let ask = "ak_DEMO0AAAAAAAAAAA"
    let state: String
    init(_ state: String) { self.state = state }
    func circlesFingerprint() async -> String? { await demo.circlesFingerprint() }

    func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
      let d = try await demo.sectionsData(method, path, query: query, body: body)
      guard method == "GET", path == "api/v1/asks", let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      let old: Value = ["state": .text(state), "slot_at": .int(1_795_620_000_000), "line": .text(state == "undone" ? "Taken back" : "")]
      return v.setting("cards", .array(cards.map { c in
        c["card"]?["obj"]?["ask"]?.string == Self.ask && c["decided"]?.isNull != false ? c.setting("decided", old) : c
      })).jsonData
    }
  }

  /// A card that came back has its buttons again, and what its Send does sends it: an answer on its way has only Take back.
  @Test(arguments: ["undone", "changed"]) func aCardThatCameBackIsSentWithItsButton(state: String) async throws {
    let m = CirclesModel(backend: CameBack(state), device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: "en"))
    await m.loadState()
    await m.loadAsks()
    #expect(m.cards.first { $0.ask == CameBack.ask }?.decided?["state"]?.string == state)
    let probe = ContrastProbe(), size = NSSize(width: 671, height: 4000)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: AsksPlace(model: m).frame(width: size.width, alignment: .topLeading).frame(maxHeight: .infinity, alignment: .top)
      .environment(\.layoutProbe, probe))
    window.contentView = host
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    func buttons() -> [String] { Self.order.filter { probe.frames["\(CameBack.ask) \($0)"] != nil } }
    await SectionListRowTests.until { !buttons().isEmpty }
    #expect(buttons() == ["send", "edit", "deny"], "\(state)")
    let card = try #require(m.cards.first { $0.ask == CameBack.ask })
    #expect(m.readyCards.contains { $0.ask == card.ask } && m.waitingCards.contains { $0.ask == card.ask }, "\(state): counted again")
    // what its Send does: what Suslik wrote, checked, then signed
    #expect(card.cardSend == .suggestion(card.suggestion?.text ?? "-"), "\(state)")
    #expect(await m.sendSuggestion(card) == .sent, "\(state)")
    #expect(m.cards.first { $0.ask == CameBack.ask }?.decided?["state"]?.string == "queued", "\(state): sent")
    await SectionListRowTests.until { buttons() == ["undo"] }
    #expect(buttons() == ["undo"], "its answer is on its way: only Take back, a button of its own")
  }

  /// The pixel rows a button's bezel covers in [frame] (points, from the top left): down the column 3 pt in from its
  /// left edge (beside its words, inside its rounded corners), what differs from the card under the line it sits on.
  static func bezelHeight(_ rep: NSBitmapImageRep, _ frame: CGRect, scale: CGFloat) -> Int {
    let x = Int(((frame.minX + 3) * scale).rounded())
    let top = Int(((frame.minY - 3) * scale).rounded()), bottom = Int(((frame.maxY + 3) * scale).rounded())
    guard x >= 0, x < rep.pixelsWide, top >= 0, bottom < rep.pixelsHigh else { return -1 }
    func rgb(_ y: Int) -> (Double, Double, Double) {
      let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) ?? .clear
      return (c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255)
    }
    let card = rgb(top)
    let rows = (top...bottom).filter { y in let c = rgb(y); return abs(c.0 - card.0) + abs(c.1 - card.1) + abs(c.2 - card.2) > 12 }
    guard let first = rows.first, let last = rows.last else { return 0 }
    return last - first + 1
  }
}
