import CoreGraphics
import Foundation
import Testing
@testable import SuslikKit

// feature: chat.markdown
/// What drawings are made of: Apple's look (DrawingLook), asked for by the layout and the painter.
@Suite struct DrawingLookTests {
  static let hues = DrawingPalette.Role.allCases.filter(\.isHue)
  static let palettes: [DrawingPalette] = [.light, .darkLook]

  // MARK: colours

  /// Words in every colour on everything a drawing puts under them, and signs on the page and on their own container.
  static func expectClear(_ p: DrawingPalette) {
    let grounds: [(String, DrawingPalette.RGBA)] = [("page", p.page)] + (["card", "surface"] as [String]).map { ($0, p.rgba(DrawingColor.parse($0)!)) }
      + hues.map { ("\($0)/15", p.rgba(.soft($0)).over(p.page)) } + hues.map { ("\($0)", p.rgba(.solid($0))) }
    let words = p.increased ? 6.95 : 4.45
    for (name, ground) in grounds {
      for role in hues + [.text, .muted, .bg] {
        let c = p.ink(.named(role, opacity: 1), on: ground, .words).over(ground).contrast(ground)
        #expect(c >= words, "\(role) on \(name): \(c)")
        #expect(p.ink(.named(role, opacity: 1), on: ground, .sign).over(ground).contrast(ground) >= (p.increased ? 4.45 : 2.95), "a sign in \(role) on \(name)")
      }
    }
  }

  @Test(arguments: palettes) func wordsAreClearOnEverything(_ p: DrawingPalette) { Self.expectClear(p) }

  /// The Mac's second text is fainter than the iPhone's.
  @Test func aFaintSecondTextIsMadeClear() {
    Self.expectClear(DrawingPalette(dark: false, colors: [.text: .init(hex: 0), .muted: .init(hex: 0, alpha: 0.5), .card: .init(hex: 0xf2f2f2), .surface: .init(hex: 0xe2e2e2), .bg: .init(hex: 0xffffff)]))
  }

  @Test func moreContrastWhereTheReaderAsksForIt() {
    for dark in [false, true] {
      let p = DrawingPalette(dark: dark, increased: true, colors: [.text: .init(hex: dark ? 0xffffff : 0), .muted: .init(hex: 0x8e8e93), .card: .init(hex: dark ? 0x1c1c1e : 0xf2f2f7),
                                                                   .surface: .init(hex: dark ? 0x38383c : 0xe2e2e8), .bg: .init(hex: dark ? 0 : 0xffffff), .blue: .init(hex: 0x0088ff), .yellow: .init(hex: 0xffcc00)])
      Self.expectClear(p)
    }
  }

  @Test func clearColoursStayAsTheyAre() {
    let p = DrawingPalette.darkLook
    #expect(p.ink(.named(.green, opacity: 1), on: p.page, .words) == p.rgba(.named(.green, opacity: 1)))
    // Written in numbers, as written.
    let fixed = DrawingColor.parse("#fefefe")!
    #expect(DrawingPalette.light.ink(fixed, on: DrawingPalette.light.page, .words) == DrawingPalette.light.rgba(fixed))
  }

  @Test func aTintUnderABoxIsTheHuesSoftContainer() {
    for s in ["blue/5", "blue/15", "blue/30"] { #expect(DrawingLook.fill(DrawingColor.parse(s)!, holds: true) == .soft(.blue)) }
    #expect(DrawingLook.fill(DrawingColor.parse("blue")!, holds: true) == .solid(.blue))
    #expect(DrawingLook.fill(DrawingColor.parse("blue")!, holds: false) == DrawingColor.parse("blue"))
    for s in ["card", "text/10", "#123456"] { #expect(DrawingLook.fill(DrawingColor.parse(s)!, holds: true) == DrawingColor.parse(s)) }
  }

  /// A soft container is whole, like a card: what the row under it is marked with does not come through.
  @Test func aSoftContainerIsNotSeenThrough() throws {
    let image = try #require(DrawingTests.make("<col h=\"40\" fill=\"orange/15\"/>", 60).image(palette: .light, scale: 1, onPage: false))
    var px = [UInt8](repeating: 0, count: 4)
    let ctx = try #require(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: -30, y: -20, width: image.width, height: image.height))
    #expect(px[3] == 255 && px[2] < 240)
  }

  /// In the pixels: words in the colour of the container they stand on, in a box and in a free drawing.
  @Test(arguments: palettes) func wordsOnTheirOwnHueArePaintedClear(_ p: DrawingPalette) throws {
    for code in ["<col pad=\"10\" fill=\"yellow/15\"><text size=\"44\" weight=\"900\" color=\"yellow\">MMM</text></col>",
                 "<svg viewBox=\"0 0 160 70\"><rect width=\"160\" height=\"70\" fill=\"yellow/15\"/><text x=\"10\" y=\"54\" font-size=\"44\" font-weight=\"900\" fill=\"yellow\">MMM</text></svg>"] {
      let px = try Self.pixels(DrawingTests.make(code, 160), p)
      let ground = px[px.count / 2].contrastGround(px)
      let most = px.map { $0.contrast(ground) }.max()!
      #expect(most >= 4.4, "\(most)")
    }
  }

  static func pixels(_ d: Drawing, _ p: DrawingPalette) throws -> [DrawingPalette.RGBA] {
    let image = try #require(d.image(palette: p, scale: 1))
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = try #require(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (0..<w * h).map { .init(red: CGFloat(px[$0 * 4]) / 255, green: CGFloat(px[$0 * 4 + 1]) / 255, blue: CGFloat(px[$0 * 4 + 2]) / 255) }
  }

  // MARK: corners

  @Test func cornersAreTheAppsOwn() {
    let size = CGSize(width: 200, height: 100)
    func corner(_ r: CGFloat?, _ outer: DrawingLook.Outer? = nil) -> CGFloat { DrawingLook.corner(r, size, in: outer) }
    #expect(corner(nil) == 16 && corner(10) == 16 && corner(28) == 16)
    #expect(corner(0) == 0 && corner(9) == 9 && corner(30) == 30)
    #expect(corner(50) == 50 && corner(999) == 50)
    #expect(corner(nil, .init(corner: 16, pad: 4)) == 12 && corner(20, .init(corner: 16, pad: 14)) == 8 && corner(6, .init(corner: 16, pad: 14)) == 6)
    #expect(DrawingLook.corner(nil, CGSize(width: 60, height: 20), in: nil) == 10)
  }

  @Test func cardsInCardsAndTiles() {
    func fills(_ code: String) -> [CGPath] { DrawingTests.make(code).steps.compactMap { if case .fill(let p, _, _) = $0 { p } else { nil } } }
    /// Whether the corner of a path's box is filled [by] points in along the diagonal.
    func covers(_ p: CGPath, _ by: CGFloat) -> Bool { let b = p.boundingBoxOfPath; return p.contains(CGPoint(x: b.minX + by, y: b.minY + by)) }
    let nested = fills("<col fill=\"card\" pad=\"6\"><col><col fill=\"surface\" h=\"60\"><text>a</text></col></col></col>")
    // A corner's arc is 0.293 of it away from the corner: 4.7 of 16, 2.9 of 10.
    #expect(nested.count == 2 && !covers(nested[0], 4) && covers(nested[0], 5.5) && !covers(nested[1], 2.4) && covers(nested[1], 3.6))
    let tile = fills("<col w=\"40\" h=\"40\" r=\"12\" fill=\"blue\"><icon name=\"moon\"/></col>")[0], circle = fills("<col w=\"40\" h=\"40\" r=\"20\" fill=\"blue\"><icon name=\"moon\"/></col>")[0]
    #expect(covers(tile, 3.4) && !covers(tile, 2) && !covers(circle, 5) && covers(circle, 6.5))
  }

  /// The system's continuous corner sets in earlier than an arc, and stays one smooth line inside its box.
  @Test(arguments: [CGSize(width: 200, height: 100), CGSize(width: 40, height: 40), CGSize(width: 90, height: 34), CGSize(width: 90, height: 32)])
  func cornersAreContinuous(_ size: CGSize) {
    let box = CGRect(origin: CGPoint(x: 5, y: 7), size: size)
    let path = DrawingLook.box(box, 16)
    let b = path.boundingBoxOfPath
    #expect(abs(b.minX - box.minX) < 0.01 && abs(b.maxX - box.maxX) < 0.01 && abs(b.minY - box.minY) < 0.01 && abs(b.maxY - box.maxY) < 0.01)
    if size.height > 60 { #expect(!path.contains(CGPoint(x: box.minX + 18, y: box.minY + 0.005)) && path.contains(CGPoint(x: box.minX + 26, y: box.minY + 0.005))) }
    // No kink: along the flattened outline no two pieces turn by more than a few degrees.
    var at = CGPoint.zero, points: [CGPoint] = []
    path.applyWithBlock { e in
      let p = e.pointee.points
      switch e.pointee.type {
      case .moveToPoint, .addLineToPoint: at = p[0]; points.append(at)
      case .addCurveToPoint:
        let from = at
        for i in 1...24 {
          let t = CGFloat(i) / 24, u = 1 - t
          func mix(_ k: KeyPath<CGPoint, CGFloat>) -> CGFloat { u * u * u * from[keyPath: k] + 3 * u * u * t * p[0][keyPath: k] + 3 * u * t * t * p[1][keyPath: k] + t * t * t * p[2][keyPath: k] }
          points.append(CGPoint(x: mix(\.x), y: mix(\.y)))
        }
        at = p[2]
      default: break
      }
    }
    var angles: [CGFloat] = []
    for (a, b) in zip(points, points.dropFirst()) where hypot(b.x - a.x, b.y - a.y) > 0.01 { angles.append(atan2(b.y - a.y, b.x - a.x)) }
    for (a, b) in zip(angles, angles.dropFirst()) {
      let turn = abs(atan2(sin(b - a), cos(b - a)))
      #expect(turn < 0.14, "a kink of \(turn) in \(size)")
    }
  }

  // MARK: icons

  /// Every symbol of the table is in the oldest system supported (26.0), by the system's own list of when each came.
  @Test func everySymbolIsInTheOldestSystem() throws {
    let url = URL(fileURLWithPath: "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist")
    let list = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
    let since = try #require(list["symbols"] as? [String: String]), years = try #require(list["year_to_release"] as? [String: [String: String]])
    #expect(DrawingLook.symbols.count > 400)
    for (name, symbol) in DrawingLook.symbols {
      #expect(DrawingIcons.icon(name) != nil, "\(name) is none of Lucide's")
      let release = since[symbol].flatMap { years[$0] }
      for system in ["iOS", "macOS"] {
        let first = release?[system] ?? "none"
        #expect(first.compare("26.0", options: .numeric) != .orderedDescending && first != "none", "\(name): \(symbol) came with \(system) \(first)")
      }
    }
  }

  static func symbols(_ code: String) -> [Drawing.Symbol] { DrawingTests.make(code).steps.compactMap { if case .symbol(let s) = $0 { s } else { nil } } }

  @Test func twoSetsOfIconsNeverMix() {
    #expect(Self.symbols("<icon name=\"moon\"/><icon name=\"sun\"/>").map(\.name) == ["moon", "sun.max"])
    #expect(DrawingLook.symbol("handshake") == nil && DrawingIcons.icon("handshake") != nil)
    #expect(Self.symbols("<icon name=\"moon\"/><col><icon name=\"handshake\"/></col>").isEmpty)
    // A name nobody knows is no icon.
    #expect(Self.symbols("<icon name=\"moon\"/><icon name=\"no-such-icon\"/>").count == 1)
  }

  @Test func iconsAreAsHeavyAsTheirText() {
    let s = Self.symbols("""
      <row><icon name="moon"/><text weight="700">a</text><text>b</text></row><row><icon name="moon"/><text>a</text></row>
      <row><col w="40" h="40" fill="blue"><icon name="moon"/></col><col><text weight="600">a</text><text>b</text></col></row>
      """)
    #expect(s.map(\.weight) == [700, 400, 600])
    #expect(DrawingLook.line(400) < DrawingLook.line(600) && DrawingLook.line(600) < DrawingLook.line(800))
  }

  /// Large text makes an icon beside it larger, not one in a badge that stays as it is.
  @Test func anIconStaysInItsBadge() {
    func sizes(_ scale: CGFloat) -> [CGFloat] {
      DrawingTests.make("<row><stack w=\"34\" h=\"34\"><svg viewBox=\"0 0 34 34\"><circle cx=\"17\" cy=\"17\" r=\"17\"/></svg><icon name=\"moon\" size=\"18\"/></stack><icon name=\"moon\" size=\"18\"/></row>", scale: scale)
        .steps.compactMap { if case .symbol(let s) = $0 { s.rect.width } else { nil } }
    }
    #expect(sizes(1) == [18, 18])
    #expect(sizes(2.4)[0] < 24 && sizes(2.4)[1] > 30)
  }

  /// Without the system's symbols the drawing still has its icon.
  @Test func anIconIsNeverMissing() throws {
    let px = try Self.pixels(DrawingTests.make("<icon name=\"moon\" size=\"40\"/>", 40), .light)
    #expect(px.contains { $0.contrast(DrawingPalette.light.page) > 10 })
  }

  // MARK: one place

  /// The renderer asks: no colour, corner or font of its own in any other file of it, in the Kit or in the apps.
  @Test func theRendererHasNoLookOfItsOwn() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let own = ["RGBA(", "CTFontCreate", "systemFont", "kCTFontWeightTrait", "cornerWidth", "cornerRadius", "roundedRect", "systemName:", "systemSymbolName", "DrawingPath.rounded", ".shadow", "glassEffect", "setShadow"]
    var seen = 0
    for dir in ["Sources/SuslikKit/Drawing", "Sources/SuslikUI/Drawing"] {
      for name in try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(dir).path) where name.hasSuffix(".swift") && !name.hasPrefix("DrawingLook") {
        seen += 1
        let text = try String(contentsOf: root.appendingPathComponent("\(dir)/\(name)"), encoding: .utf8)
        for (i, line) in text.components(separatedBy: "\n").enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
          // A rect of a free drawing keeps the corners it was drawn with.
          let free: Set<String> = name == "DrawingPath.swift" ? ["cornerWidth", "roundedRect"] : name == "DrawingSVG.swift" ? ["DrawingPath.rounded"] : []
          for word in own where line.contains(word) && !free.contains(word) { Issue.record("\(name):\(i + 1) has \(word): ask DrawingLook") }
        }
      }
    }
    #expect(seen >= 9)
  }
}

private extension DrawingPalette.RGBA {
  /// The colour most of the picture's middle has: what the words stand on.
  func contrastGround(_ px: [DrawingPalette.RGBA]) -> DrawingPalette.RGBA {
    Dictionary(grouping: px.filter { $0 != px[0] }) { $0 }.max { $0.value.count < $1.value.count }?.key ?? self
  }
}
