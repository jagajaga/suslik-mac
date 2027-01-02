import AppKit
import Testing
@testable import SuslikKit
@testable import SuslikUI

// feature: chat.markdown
/// A drawing in the system's own colours and symbols, as this Mac has them (DrawingLook+System).
@MainActor @Suite struct DrawingSystemLookTests {
  @Test(arguments: [(false, false), (true, false), (false, true), (true, true)]) func wordsAreClearInTheSystemsColours(_ dark: Bool, _ increased: Bool) {
    let p = DrawingPalette.app(dark: dark, increased: increased)
    let hues = DrawingPalette.Role.allCases.filter(\.isHue)
    let grounds = [p.page, p.rgba(.named(.card, opacity: 1)), p.rgba(.named(.surface, opacity: 1))] + hues.map { p.rgba(.soft($0)).over(p.page) } + hues.map { p.rgba(.solid($0)) }
    for ground in grounds {
      #expect(ground.alpha == 1)
      for role in hues + [.text, .muted, .bg] {
        let c = p.ink(.named(role, opacity: 1), on: ground, .words).over(ground).contrast(ground)
        #expect(c >= (increased ? 6.95 : 4.45), "\(role) on \(ground): \(c)")
      }
    }
    // A line shows on the page and on a card.
    for ground in grounds.prefix(2) { #expect(p.rgba(.named(.border, opacity: 1)).contrast(ground) > 1.15) }
    // The system's colours, not our own.
    #expect(p.dark == dark && p != (dark ? .darkLook : .light))
    #expect(Set(hues.map { p.rgba(.named($0, opacity: 1)) }).count >= hues.count - 1)
  }

  @Test func theLookFollowsTheWindow() throws {
    for (name, dark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true), (.vibrantLight, false), (.vibrantDark, true)] {
      #expect(DrawingPalette.app(try #require(NSAppearance(named: name))).dark == dark, "\(name.rawValue)")
    }
  }

  /// Every symbol of the table is drawn, whole: nothing of it at the picture's edge.
  @Test func everySymbolIsDrawn() throws {
    let make = try #require(DrawingPalette.app(dark: false, increased: false).symbols?.make)
    let side = 53
    for symbol in Set(DrawingLook.symbols.values) {
      for weight in [CGFloat(400), 700] {
        let image = try #require(make(symbol, side, 44 * DrawingLook.symbolSize, weight), "\(symbol)")
        let data = try #require(image.dataProvider?.data as Data?)
        let px = [UInt8](data)
        #expect(px.contains { $0 > 200 }, "\(symbol) is empty")
        let edge = (0..<side).flatMap { [px[$0], px[(side - 1) * side + $0], px[$0 * side], px[$0 * side + side - 1]] }
        #expect(edge.allSatisfy { $0 < 30 }, "\(symbol) is cut")
      }
    }
  }
}
