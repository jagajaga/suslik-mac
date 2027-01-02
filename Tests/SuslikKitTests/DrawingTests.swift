import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import SuslikKit

// feature: chat.markdown
/// The pictures drawn in answers (```view blocks): what the format promises, hostile input, and answers still arriving.
@Suite struct DrawingTests {
  /// A letter, a shape or a line as it ends up in the picture.
  struct Mark: Equatable, CustomStringConvertible {
    var kind: Character
    var box: CGRect
    /// Glyphs of a line of text.
    var count = 0
    var color: DrawingColor?
    var description: String { "\(kind)\(count) (\(Int(box.minX)) \(Int(box.minY)) \(Int(box.width))x\(Int(box.height)))" }
  }

  static func marks(_ d: Drawing) -> [Mark] {
    var out: [Mark] = []
    var stack: [CGAffineTransform] = []
    var now = CGAffineTransform.identity
    func color(_ p: Drawing.Paint) -> DrawingColor? { switch p { case .color(let c), .ink(let c, _): c; case .gradient: nil } }
    for s in d.steps {
      switch s {
      case .save: stack.append(now)
      case .restore: now = stack.popLast() ?? .identity
      case .transform(let t): now = t.concatenating(now)
      case .fill(let p, let paint, _): out.append(Mark(kind: "f", box: p.boundingBoxOfPath.applying(now), color: color(paint)))
      case .stroke(let p, let paint, _): out.append(Mark(kind: "s", box: p.boundingBoxOfPath.applying(now), color: color(paint)))
      case .text(let line, let at):
        var up: CGFloat = 0, down: CGFloat = 0
        let w = CTLineGetTypographicBounds(line, &up, &down, nil) - CTLineGetTrailingWhitespaceWidth(line)
        out.append(Mark(kind: "t", box: CGRect(x: at.x, y: at.y - up, width: w, height: up + down).applying(now), count: CTLineGetGlyphCount(line)))
      case .symbol(let i): out.append(Mark(kind: "i", box: i.rect.applying(now), color: i.color))
      default: break
      }
    }
    return out
  }

  static func make(_ code: String, _ width: CGFloat = 360, scale: CGFloat = 1, partial: Bool = false) -> Drawing {
    DrawingLayout.make(DrawingSource(code: code, partial: partial), width: width, fontScale: scale)
  }
  static func marks(_ code: String, _ width: CGFloat = 360) -> [Mark] { marks(make(code, width)) }
  static func texts(_ code: String, _ width: CGFloat = 360) -> [Mark] { marks(code, width).filter { $0.kind == "t" } }

  static let fixtures: [String] = {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Drawings")
    return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
  }()
  static func fixture(_ name: String) throws -> String {
    try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Drawings/\(name)"), encoding: .utf8)
  }
  static func drawings(_ text: String, streaming: Bool = false) -> [DrawingSource] {
    Markdown.blocks(text, streaming: streaming).compactMap { if case .drawing(let d) = $0 { d } else { nil } }
  }

  // MARK: Real answers

  @Test func thereAreFixtures() { #expect(Self.fixtures.count >= 6) }

  @Test(arguments: fixtures) func fixtureStaysInside(_ name: String) throws {
    let sources = Self.drawings(try Self.fixture(name))
    #expect(!sources.isEmpty)
    for s in sources {
      #expect(!s.title.isEmpty && !s.partial)
      for width in [CGFloat(256), 288, 320, 360, 430, 560, 700] {
        for scale in [CGFloat(1), 1.35] {
          let d = DrawingLayout.make(s, width: width, fontScale: scale)
          #expect(!d.isEmpty && d.size.height > 20 && d.size.height <= DrawingLayout.maxHeight)
          #expect(d.size.width == width)
          for m in Self.marks(d) {
            #expect(m.box.minX >= -1 && m.box.maxX <= width + 1, "\(name) at \(width), text x\(scale): \(m)")
            #expect(m.box.minY >= -1 && m.box.maxY <= d.size.height + 1, "\(name) at \(width), text x\(scale): \(m)")
          }
        }
      }
    }
  }

  /// Cut anywhere, as it arrives: it never fails, what stands never moves and the block never gets shorter.
  @Test(arguments: fixtures) func fixtureCutAnywhere(_ name: String) throws {
    for source in Self.drawings(try Self.fixture(name)) {
      let letters = Array(source.code.unicodeScalars)
      struct Cut { var height: CGFloat; var texts: [Mark] }
      // Every third letter, and the end: as the parts of an answer come.
      let places = Array(stride(from: 0, to: letters.count, by: 3)) + [letters.count]
      let cuts = Unchecked<UnsafeMutableBufferPointer<Cut>>(.allocate(capacity: places.count))
      defer { cuts.value.deinitialize(); cuts.value.deallocate() }
      DispatchQueue.concurrentPerform(iterations: places.count) { i in
        let n = places[i]
        var s = String.UnicodeScalarView()
        s.append(contentsOf: letters[0..<n])
        let d = Self.make(String(s), 360, partial: n < letters.count)
        cuts.value.initializeElement(at: i, to: Cut(height: d.size.height, texts: Self.marks(d).filter { $0.kind == "t" }))
      }
      for i in 1..<places.count {
        let n = places[i], a = cuts.value[i - 1], b = cuts.value[i]
        #expect(b.height >= a.height, "\(name), \(source.title): shorter at \(n)")
        for t in a.texts where !b.texts.contains(where: { abs($0.box.minX - t.box.minX) < 0.6 && abs($0.box.minY - t.box.minY) < 0.6 }) {
          Issue.record("\(name), \(source.title): \(t) moved at \(n): …\(String(String.UnicodeScalarView(letters[max(0, n - 40)..<n])))")
          break
        }
      }
    }
  }

  /// What the rest of its words could still shift waits for them.
  @Test func centredWordsWaitForTheirEnd() {
    #expect(Self.marks(Self.make("<col align=\"center\">Half a sen", partial: true)).isEmpty)
    #expect(Self.marks(Self.make("<col align=\"center\"><text>Half a sen", partial: true)).isEmpty)
    #expect(!Self.marks(Self.make("<col><text>Half a sentence", partial: true)).isEmpty)
  }

  @Test(arguments: fixtures) func fixtureIsFast(_ name: String) throws {
    let sources = Self.drawings(try Self.fixture(name))
    _ = sources.map { DrawingLayout.make($0, width: 360) }
    var best = Double.infinity
    // The thread's own time: the other tests running beside it do not count.
    for _ in 0..<5 {
      let t = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      for s in sources { _ = DrawingLayout.make(s, width: 360) }
      best = min(best, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - t) / 1e6)
    }
    print("drawings: \(name) \(sources.count) blocks, \(String(format: "%.2f", best)) ms")
    // A debug build on a busy Mac; the promise itself is 16 ms.
    #expect(best < 60)
  }

  // MARK: Hostile input

  @Test(arguments: [
    "", "<", "<<<<", ">", "</col></col></col>", "<col", "<col gap=", "<col gap=\"", "<col gap=\"1", "<!--", "<!DOCTYPE", "<![CDATA[", "<?xml",
    "<svg>", "<svg viewBox=\"0 0 0 0\"/>", "<svg viewBox=\"0 0 -5 -5\"><rect width=\"9\" height=\"9\"/></svg>", "<svg viewBox=\"nan inf 1e999 -1e999\"><rect width=\"1\" height=\"1\"/></svg>",
    "<col w=\"1e308\" h=\"1e308\" pad=\"1e308\" gap=\"-1e308\" r=\"1e308\"><text size=\"1e308\">a</text></col>",
    "<col w=\"NaN\" h=\"-5\" pad=\"-9 -9\" grow=\"-1\" opacity=\"NaN\"><text size=\"NaN\" weight=\"NaN\" lines=\"-3\">a</text></col>",
    "<grid cols=\"0\"><text>a</text></grid>", "<grid cols=\"-1\"><text>a</text></grid>", "<grid cols=\"999999999999999999999\"><text>a</text></grid>",
    "<svg viewBox=\"0 0 100 100\"><path d=\"M0 0 L1e999 NaN A0 0 0 5 9 1 1 C Z Z Q 1\"/></svg>",
    "<svg viewBox=\"0 0 100 100\"><path d=\"M0 0 a1e-300 1e300 7 1 0 5 5\" stroke-dasharray=\"0 0 0\" stroke-width=\"1e99\"/></svg>",
    "<svg viewBox=\"0 0 100 100\"><path d=\"M0 0 H90\" stroke=\"red\" stroke-dasharray=\"0.0000001\"/></svg>",
    "<svg viewBox=\"0 0 9 9\"><defs><g id=\"a\"><use href=\"#a\"/></g><marker id=\"m\"><path d=\"M0 0 L9 9\" marker-end=\"url(#m)\"/></marker><clipPath id=\"c\" clip-path=\"url(#c)\"><rect width=\"9\" height=\"9\" clip-path=\"url(#c)\"/></clipPath></defs><path d=\"M0 0 L9 9 L0 9\" marker-mid=\"url(#m)\" clip-path=\"url(#c)\"/></svg>",
    "<svg viewBox=\"0 0 9 9\"><rect width=\"9\" height=\"9\" fill=\"url(#g)\"/><linearGradient id=\"g\" gradientTransform=\"scale(0)\"><stop offset=\"NaN\"/></linearGradient></svg>",
    "<svg viewBox=\"0 0 9 9\"><g transform=\"scale(1e300) rotate(NaN) matrix(1 2 3) skewX(90)\"><rect width=\"9\" height=\"9\"/></g></svg>",
    "<svg viewBox=\"0 0 1000000 1\"><rect width=\"9\" height=\"9\"/></svg>", "<svg viewBox=\"0 0 1 1000000\"><rect width=\"1\" height=\"9\"/></svg>",
    "<text>&#x110000; &#xD800; &#0; &bogus; &amp</text>", "<text>\u{0}\u{FFFF}\u{202E}abc\u{200B}</text>", "<icon name=\"../../etc\"/>", "<icon size=\"1e9\" name=\"moon\"/>",
  ]) func hostileInputIsHarmless(_ code: String) {
    for partial in [false, true] {
      for width in [CGFloat.nan, .infinity, -1, 0, 1, 288, 1e9] {
        let d = Self.make(code, width, partial: partial)
        #expect(d.size.width.isFinite && d.size.width <= DrawingLayout.maxWidth && d.size.height.isFinite && d.size.height <= DrawingLayout.maxHeight)
        if width == 288 { _ = d.image(palette: .light, scale: 1); _ = d.png(palette: .darkLook, scale: 1) }
      }
    }
  }

  @Test func scriptsAddressesAndEntitiesDoNothing() {
    let code = """
      <!DOCTYPE x [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;">]>
      <title>Safe</title>
      <script>alert("boo")</script><style>* { color: red }</style>
      <col onclick="alert(1)"><text>Hello</text><image href="https://tracker.example/a.png"/><img src="https://tracker.example/b.png"/></col>
      <svg viewBox="0 0 10 10"><image href="https://tracker.example/c.png" width="10" height="10"/><use href="https://tracker.example/d.svg#x"/></svg>
      """
    let d = Self.make(code)
    #expect(d.title == "Safe")
    #expect(d.texts.contains("Hello"))
    for t in d.texts { #expect(!t.contains("alert") && !t.contains("color") && !t.contains("aaaa") && !t.contains("http")) }
    // Only the five entities of XML are read.
    #expect(Self.make("<text>&lt;b&gt; &amp; &quot;x&apos; &b;</text>").texts == ["<b> & \"x' &b;"])
    #expect(Self.make("<text>a < b && c > d</text>").texts == ["a < b && c > d"])
  }

  @Test func linksOpenOnlyWhatAnAppOpens() {
    let d = Self.make("<text>[a](https://a.example) [b](javascript:alert(1)) [c](file:///etc/passwd) [d](suslik://chat/1)</text>")
    #expect(d.links.map(\.url.absoluteString) == ["https://a.example", "suslik://chat/1"])
    #expect(d.link(at: CGPoint(x: d.links[0].rect.midX, y: d.links[0].rect.midY))?.host() == "a.example")
  }

  @Test func endlessNestingAndCountsStop() {
    let deep = String(repeating: "<col>", count: 20_000) + "<text>x</text>"
    _ = Self.make(deep)
    let bold = "<text>" + String(repeating: "*", count: 50_000) + "</text>"
    _ = Self.make(bold)
    let wide = "<row>" + String(repeating: "<text>ab cd</text>", count: 6_000) + "</row>"
    #expect(Self.marks(wide).filter { $0.kind == "t" }.count <= DrawingParser.maxElements * 2)
    // Nesting: 24 is drawn, deeper is left out.
    func nested(_ n: Int) -> String { String(repeating: "<col>", count: n - 1) + "<text>deep</text>" + String(repeating: "</col>", count: n - 1) + "<text>after</text>" }
    #expect(Self.make(nested(DrawingParser.maxDepth)).texts == ["deep", "after"])
    #expect(Self.make(nested(DrawingParser.maxDepth + 1)).texts.last == "after")
  }

  @Test func limits() {
    // 100 KB of code, then nothing more.
    let filler = String(repeating: " ", count: DrawingParser.maxBytes)
    #expect(Self.make("<text>first</text>" + filler + "<text>last</text>").texts == ["first"])
    // 1500 elements.
    let many = Self.make("<svg viewBox=\"0 0 10 10\">" + String(repeating: "<rect width=\"1\" height=\"1\"/>", count: 3_000) + "</svg>")
    #expect(Self.marks(many).count <= DrawingParser.maxElements && Self.marks(many).count > DrawingParser.maxElements - 10)
    // 3000 high.
    #expect(Self.make(String(repeating: "<text>line</text>", count: 400)).size.height == DrawingLayout.maxHeight)
    #expect(Self.make("<col h=\"99999\" fill=\"red\"/>").size.height <= DrawingLayout.maxHeight)
    // 700 wide.
    #expect(Self.make("<text>x</text>", 2_000).size.width == 700)
    // Text from 12 to 44.
    func height(_ size: Int) -> CGFloat { Self.make("<text size=\"\(size)\">x</text>").size.height }
    #expect(height(2) == height(12) && height(12) < height(15) && height(44) == height(400))
  }

  @Test func nothingToDrawShowsItsTitle() {
    let d = Self.make("<title>A map</title><unknown a=\"1\"></unknown>")
    #expect(d.isEmpty && d.size.height > 10 && Self.marks(d).count == 1 && d.title == "A map")
    // Not while it is written: the picture is about to come.
    #expect(Self.make("<title>A map</title>", partial: true).size.height == 0)
    #expect(Self.make("").size.height == 0)
  }

  @Test func unknownTagsDrawTheirContent() {
    #expect(Self.make("<section><header>One</header><p>Two</p></section>").texts == ["One", "Two"])
    #expect(Self.make("<box><text>in a box</text></box>").texts == ["in a box"])
  }

  // MARK: What reading needs

  @Test func wordsAndNumbersNeverBreak() {
    // Three columns do not hold the word at this width; fewer do.
    let grid = "<grid cols=\"3\" gap=\"10\"><text>Characteristically</text><text>b</text><text>c</text></grid>"
    let narrow = Self.texts(grid, 288), wide = Self.texts(grid, 600)
    #expect(Set(wide.map { Int($0.box.minY) }).count == 1)
    #expect(Set(narrow.map { Int($0.box.minY) }).count > 1)
    #expect(narrow.allSatisfy { $0.count == 18 || $0.count == 1 })
    // `w` gives way.
    #expect(Self.texts("<col w=\"20\"><text>Characteristically</text></col>").map(\.count) == [18])
    // Numbers keep their unit.
    for s in ["22 750 ₽", "1 000 000 km", "9 m/s"] {
      let words = DrawingText.keepNumbers("costs \(s) now")
      #expect(words.contains(s.replacingOccurrences(of: " ", with: "\u{A0}")), "\(words)")
    }
  }

  @Test func longTextNeedsARoomyColumn() {
    let long = "a long text of many short words that takes more than two lines when it is narrow"
    let grid = "<grid cols=\"4\" gap=\"8\">" + String(repeating: "<text>\(long)</text>", count: 4) + "</grid>"
    let columns = Set(Self.texts(grid, 360).map { Int($0.box.minX) })
    #expect(columns.count == 2)
    let row = "<row gap=\"8\">" + String(repeating: "<text grow=\"1\">\(long)</text>", count: 4) + "</row>"
    #expect(Set(Self.texts(row, 360).map { Int($0.box.minX) }).count <= 2)
  }

  @Test func gridCellsOfARowAreEquallyHigh() {
    let m = Self.marks("<grid cols=\"2\" gap=\"10\"><col fill=\"card\"><text>a</text></col><col fill=\"card\"><text>a b c d e f g h i j k l m n o p q r s t u v w x y z a b c d e f g h i j k l m n o p</text></col></grid>", 320).filter { $0.kind == "f" }
    #expect(m.count == 2 && m[0].box.height == m[1].box.height && m[0].box.height > 30)
  }

  @Test func svgTextShrinksToFit() {
    // Into the picture, and into the rect it stands in, but never below 75 %.
    let free = Self.texts("<svg viewBox=\"0 0 360 40\"><text x=\"200\" y=\"20\" font-size=\"14\">twenty letters long ok</text></svg>")[0].box
    let out = Self.texts("<svg viewBox=\"0 0 360 40\"><text x=\"222\" y=\"20\" font-size=\"14\">twenty letters long ok</text></svg>")[0].box
    #expect(out.width < free.width && out.maxX <= 360)
    let inRect = Self.texts("<svg viewBox=\"0 0 360 60\"><rect x=\"10\" y=\"10\" width=\"150\" height=\"40\"/><text x=\"85\" y=\"34\" text-anchor=\"middle\" font-size=\"14\">twenty letters long ok</text></svg>")[0].box
    #expect(inRect.minX >= 15.5 && inRect.maxX <= 154.5 && inRect.width >= free.width * 0.74)
    let least = Self.texts("<svg viewBox=\"0 0 360 60\"><rect x=\"10\" y=\"10\" width=\"100\" height=\"40\"/><text x=\"60\" y=\"34\" text-anchor=\"middle\" font-size=\"14\">twenty letters long ok</text></svg>")[0].box
    // (Small letters stand a little wider apart.)
    #expect(least.width > free.width * 0.745 && least.width < free.width * 0.8, "\(least.width) of \(free.width)")
  }

  @Test func aPictureDoesNotGrowWithoutEnd() {
    func at(_ before: String, _ attributes: String = "", _ after: String = "", width: CGFloat = 700) -> CGRect {
      let d = Self.make("\(before)<svg viewBox=\"0 0 200 100\" \(attributes)><rect width=\"200\" height=\"100\" fill=\"red\"/></svg>\(after)", width)
      return Self.marks(d).first { $0.color == DrawingColor.parse("red") }?.box ?? .null
    }
    func near(_ a: CGRect, _ x: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Bool {
      abs(a.minX - x) < 0.5 && abs(a.width - w) < 0.5 && abs(a.height - h) < 0.5
    }
    // At most 1.25 times its units, from the left like the text; no higher than it is drawn.
    #expect(near(at(""), 0, 250, 125))
    #expect(Self.make("<svg viewBox=\"0 0 200 100\"><rect width=\"200\" height=\"100\"/></svg>", 700).size.height < 130)
    // As before where there is less room, and when it was given a width.
    #expect(near(at("", width: 180), 0, 180, 90))
    #expect(near(at("", "w=\"400\""), 0, 400, 200) && near(at("", "w=\"100%\""), 0, 700, 350))
    // In the middle of a card, however deep in it; where it is told to stand, there.
    #expect(near(at("<col fill=\"card\">", "", "</col>"), 225, 250, 125) && near(at("<col stroke=\"border\"><col>", "", "</col></col>"), 225, 250, 125))
    #expect(near(at("", "fill=\"card\""), 225, 250, 125) && near(at("<col align=\"end\">", "", "</col>"), 450, 250, 125))
    // A height of its own holds its width too.
    #expect(near(at("", "h=\"50\""), 0, 100, 50))
    // Beside words it leaves them the room, with no hole between; what lies over it stays over it.
    let row = "<svg viewBox=\"0 0 200 100\"><rect width=\"200\" height=\"100\" fill=\"red\"/></svg><text>Beside</text>"
    #expect(abs((Self.texts("<row gap=\"10\">\(row)</row>", 700).first?.box.minX ?? 0) - 260) < 1)
    #expect(abs((Self.texts("<stack>\(row)</stack>", 700).first?.box.midX ?? 0) - 125) < 1)
  }

  @Test func linesAreCutWithAnEllipsis() {
    let long = String(repeating: "word ", count: 80)
    #expect(Self.texts("<text lines=\"2\">\(long)</text>").count == 2)
    #expect(Self.texts("<text>\(long)</text>").count > 4)
  }

  @Test func textIsAsHeavyAsAsked() {
    func width(_ attributes: String) -> CGFloat { Self.texts("<text \(attributes)>Hamburgefonts and more</text>")[0].box.width }
    #expect(width("") < width("weight=\"600\""))
    #expect(width("weight=\"600\"") < width("weight=\"800\""))
    #expect(Self.texts("<text>**Hamburgefonts and more**</text>")[0].box.width > width(""))
  }

  @Test func colours() {
    #expect(DrawingColor.parse("blue/15") != DrawingColor.parse("blue"))
    #expect(DrawingColor.parse("var(--blue)") == DrawingColor.parse("blue"))
    #expect(DrawingColor.parse("none") == nil)
    #expect(DrawingColor.parse("chartreuse-ish") == .text)
    #expect(DrawingColor.parse("currentColor", current: DrawingColor.parse("red")!) == DrawingColor.parse("red"))
    let c = DrawingPalette.light.rgba(DrawingColor.parse("#f80")!)
    #expect(abs(c.red - 1) < 0.01 && abs(c.green - 0.533) < 0.01 && c.blue < 0.01)
    for n in DrawingColor.Name.allCases { #expect(DrawingColor.parse(n.rawValue) != nil) }
    // Each hue has its own value in the dark.
    #expect(DrawingPalette.light.rgba(DrawingColor.parse("blue")!) != DrawingPalette.darkLook.rgba(DrawingColor.parse("blue")!))
  }

  /// Measured on the pixels: what is drawn is there, in its colour.
  @Test func itPaints() throws {
    let d = Self.make("<col h=\"40\" fill=\"#ff0000\"/>", 100)
    let image = try #require(d.image(palette: .light, scale: 1))
    var px = [UInt8](repeating: 0, count: 4)
    let ctx = try #require(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: -50, y: -20, width: image.width, height: image.height))
    #expect(px[0] > 240 && px[1] < 15 && px[2] < 15)
  }

  /// A soft dark gradient has a grain in it: no row of pixels is one flat colour, which is what shows as stripes.
  @Test(arguments: [DrawingPalette.light, .darkLook]) func softGradientsHaveNoStripes(_ palette: DrawingPalette) throws {
    let code = """
      <svg viewBox="0 0 200 200"><defs><linearGradient id="g" x2="0" y2="1"><stop offset="0" stop-color="text/2"/><stop offset="1" stop-color="text/8"/></linearGradient></defs>
      <rect width="200" height="200" fill="url(#g)"/></svg>
      """
    let image = try #require(Self.make(code, 200).image(palette: palette, scale: 2))
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = try #require(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var flat = 0
    for y in 4..<h - 4 {
      let row = (4..<w - 4).map { px[(y * w + $0) * 4 + 1] }
      if Set(row).count < 2 { flat += 1 }
      #expect(row.max()! - row.min()! <= 4, "a grain nobody sees")
    }
    #expect(flat == 0, "\(flat) flat rows of \(h)")
  }

  // MARK: Icons

  @Test func iconsAreFoundByName() throws {
    for name in ["moon", "arrow-down", "circle-x", "zap"] { #expect(Self.marks("<icon name=\"\(name)\"/>").isEmpty == false, "\(name)") }
    let url = try #require(ShippedResources.url("drawing", "lucide.json"))
    let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
    #expect(all.count > 2_500)
    for (name, shapes) in all { #expect(DrawingIcons.shapes(name) == shapes, "\(name)") }
    #expect(DrawingIcons.shapes("no-such-icon") == nil && DrawingIcons.shapes("") == nil && DrawingIcons.shapes("a\"b") == nil)
  }

  @Test func anUnknownIconLeavesNoGap() {
    let with = Self.texts("<row gap=\"12\"><icon name=\"no-such-icon\"/><text>a</text></row>")[0].box
    #expect(with.minX == Self.texts("<row gap=\"12\"><text>a</text></row>")[0].box.minX)
  }

  // MARK: In a message

  @Test func blocksAreFoundAnywhere() {
    let text = "One\n\n```view\n<title>A</title><text>x</text>\n```\n\nTwo\n\n```svg\n<svg viewBox=\"0 0 9 9\"><rect width=\"9\" height=\"9\"/></svg>\n```\n```swift\nlet a = 1\n```"
    #expect(Self.drawings(text).map(\.title) == ["A", ""])
    #expect(Self.drawings(text).allSatisfy { !$0.partial })
    // Still arriving: the open block is drawn as far as it came, never shown as code.
    let open = Markdown.blocks("One\n\n```view\n<title>A</title><text>x", streaming: true)
    guard case .drawing(let d)? = open.last else { Issue.record("no drawing"); return }
    #expect(d.partial && d.title == "A")
    for n in 1...7 {
      for case .code in Markdown.blocks("One\n\n" + "```view".prefix(n), streaming: true) { Issue.record("code at \(n)") }
    }
  }

  @Test func copiedSearchedAndAnnouncedAsItsTitle() {
    let text = "One\n\n```view\n<title>A map</title>\n<text>x</text>\n```\n\nTwo\n\n```svg\n<svg/>\n```\n\nThree"
    #expect(Markdown.words(text) == "One\n\n[A map]\n\nTwo\n\nThree")
    #expect(!Markdown.preview(text).contains("<") && Markdown.preview(text).contains("[A map]"))
    #expect(Markdown.words("```swift\nlet a = 1\n```") == "```swift\nlet a = 1\n```")
    #expect(Markdown.words("plain") == "plain")
  }

  @Test func itIsReadAloudAsSentences() {
    let d = Drawing(size: .zero, title: "The boat", texts: ["84 %", "Open until 18:00.", "", "Fuel"], links: [], steps: [], isEmpty: false)
    #expect(d.spoken == "The boat. 84 %. Open until 18:00. Fuel")
  }

  @Test func rulesAreRules() {
    for s in ["---", "***", "___", "- - -"] {
      #expect(Markdown.blocks("a\n\n\(s)\n\nb").contains { if case .rule = $0 { true } else { false } }, "\(s)")
    }
    #expect(!Markdown.blocks("a\n\n--\n\nb").contains { if case .rule = $0 { true } else { false } })
  }

  @Test func webSourcesAfterASentence() {
    func pills(_ s: String) -> [String] { Markdown.pills(Markdown.inline(s)).map(\.pill.words) }
    #expect(pills("It is so. [The paper](https://a.example/x)") == ["The paper"])
    #expect(pills("It is so. [One](https://a.example) [Two](https://b.example)") == ["One", "Two"])
    #expect(pills("It is so. [One](https://a.example) Then more.") == ["One"])
    #expect(pills("See [the paper](https://a.example/x) for more.").isEmpty)
    #expect(pills("It is so. [The paper](https://a.example/x) says it.").isEmpty)
    #expect(pills("It is so. [\(String(repeating: "long ", count: 9))](https://a.example/x)").isEmpty)
    #expect(pills("It is so. [Call](suslik://meeting/1)").isEmpty)
    let long = Markdown.pills(Markdown.inline("So. [A title of more than thirty letters](https://a.example)"))[0].pill
    #expect(long.shown.hasSuffix("…") && long.shown.count <= SourcePill.maxShown && long.host == "a.example")
  }

  @Test func theCacheKnowsWidthAndTextSize() {
    let s = DrawingSource(code: "<text>cached</text>")
    let a = DrawingCache.drawing(s, width: 300)
    #expect(DrawingCache.ready(s, width: 300) === a && DrawingCache.drawing(s, width: 300) === a)
    #expect(DrawingCache.ready(s, width: 301) == nil && DrawingCache.ready(s, width: 300, fontScale: 1.2) == nil)
    DrawingCache.prepare(["```view\n<text>prepared</text>\n```"], width: 310)
    #expect(DrawingCache.ready(DrawingSource(code: "<text>prepared</text>"), width: 310) != nil)
  }
}
