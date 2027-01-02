import AppKit
import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// An answer's drawings and web sources in the Mac chat's text. feature: chat.drawings, chat.markdown, chat.sources
@MainActor
@Suite struct DrawingInChatTests {
  static let text = """
    # One

    Before. [The paper](https://a.example/x)

    ```view
    <title>A map</title>
    <grid cols="3" gap="10"><col pad="12" fill="card"><text>Left part</text></col><col pad="12" fill="card"><text>Middle part</text></col><col pad="12" fill="card"><text>Right part</text></col></grid>
    ```

    After.
    """

  /// The document laid out [width] wide.
  static func laidOut(_ text: String, _ width: CGFloat, scale: CGFloat = 1) -> (storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer) {
    let storage = NSTextStorage(attributedString: MessageDocument.build(text: text, images: [], loaded: [:], color: .labelColor, width: width, scale: scale))
    let manager = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    return (storage, manager, container)
  }

  /// Its place in the text is as high as the drawing is at that width, at once: nothing under it moves when it is drawn.
  @Test(arguments: [300, 480, 640, 900, 1400] as [CGFloat], [1, 1.3] as [CGFloat]) func itsPlaceIsItsHeight(width: CGFloat, scale: CGFloat) throws {
    let (storage, manager, _) = Self.laidOut(Self.text, width, scale: scale)
    var found = 0
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { a, r, _ in
      guard let a = a as? DrawingAttachment else { return }
      found += 1
      let glyph = manager.glyphIndexForCharacter(at: r.location)
      let size = manager.attachmentSize(forGlyphAt: glyph)
      let drawing = a.drawing(width: size.width)
      #expect(abs(size.height - drawing.size.height) < 1 && size.height > 30)
      #expect(size.width <= min(width, DrawingCache.maxWidth) && size.width > min(width, DrawingCache.maxWidth) - 3)
      let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
      #expect(line.height >= size.height && line.height < size.height + 24)
      #expect(a.image(forBounds: NSRect(origin: .zero, size: size), textContainer: nil, characterIndex: 0)?.size == drawing.size)
    }
    #expect(found == 1)
  }

  @Test func copiedAsWords() {
    let s = Self.laidOut(Self.text, 640).storage
    let words = MessageTextView.words(s, NSRange(location: 0, length: s.length))
    #expect(words == "One\nBefore. The paper\n[A map]\nAfter.")
  }

  @Test func threeHeadingSizes() {
    let s = Self.laidOut("# One\n\n## Two\n\n### Three\n\nText", 640).storage
    func size(_ word: String) -> CGFloat { (s.attribute(.font, at: (s.string as NSString).range(of: word).location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 }
    #expect(size("One") > size("Two") + 1 && size("Two") > size("Three") + 1 && size("Three") > size("Text") + 1)
  }

  /// A chip never breaks over two lines.
  @Test func aSourceStaysWhole() {
    let (storage, manager, _) = Self.laidOut("Some words before it all ends here. [A longer name of a page](https://a.example/x)", 260)
    let box = (storage.string as NSString).range(of: "A\u{A0}longer")
    #expect(box.location != NSNotFound)
    var whole = NSRange()
    _ = storage.attribute(SourceLook.key, at: box.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
    let first = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: whole.location), effectiveRange: nil)
    let last = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: NSMaxRange(whole) - 1), effectiveRange: nil)
    #expect(first == last)
  }

  /// One drawing and one chip for both apps: nobody draws their own, and no web view draws an answer.
  @Test func oneDrawingOneChip() throws {
    var painters: [String] = [], chips: [String] = []
    for f in SelectionSummaryGuardTests.swiftFiles() {
      let s = try String(contentsOf: f, encoding: .utf8), name = f.lastPathComponent
      if s.contains("DrawingLayout.make(") || s.contains("DrawingParser.") { painters.append(name) }
      if s.contains("Markdown.pills("), !s.contains("SourceChipLook"), !s.contains("SourceLook.text(") { chips.append(name) }
    }
    #expect(painters.isEmpty, "Use DrawingBlock or DrawingAttachment: \(painters)")
    #expect(chips.isEmpty, "Draw sources as SourceChipLook says: \(chips)")
  }
}

/// While an answer with drawings is written, and how they look. feature: chat.drawings, chat.stream
@MainActor @Suite(.serialized) struct DrawingStreamTests {
  /// Cut at many places, as it arrives: the row only grows, and what stands in it stays where it is.
  @Test func anAnswerBeingWrittenOnlyGrows() async throws {
    let h = ChatListTests.Harness(width: 820, height: 900)
    let whole = DemoBackend.drawingAnswers[2]
    var messages = ChatListTests.messages(2)
    messages.append(Message(id: 9_100, chatId: ChatListTests.chat.id, role: "assistant", text: "Almost", date: messages.last!.date + 60))
    messages[2].streaming = true
    await h.show(messages, request: ScrollRequest(message: nil, animated: false))
    var height: CGFloat = 0
    for n in stride(from: 20, through: whole.count, by: 61) {
      messages[2].text = String(whole.prefix(n))
      await h.show(messages)
      let now = h.list.table.view.rect(ofRow: 2).height
      // A paragraph's last line may close up when its Markdown closes ("**gas" and then "**gas**"); a drawing never.
      #expect(now >= height - 1, "shorter at \(n): \(height) -> \(now)")
      height = now
    }
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter drawingSnapshots`: every answer with drawings in the chat's list (the demo's
  /// and the fixtures), at a narrow, a usual and a wide window's column, light and dark, and what scrolling past them costs.
  @Test func drawingSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("SuslikKitTests/Fixtures/Drawings")
    var answers = DemoBackend.drawingAnswers.enumerated().map { ("demo\($0.offset + 1)", $0.element) }
    for f in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() where f.hasSuffix(".md") {
      answers.append((String(f.dropLast(3)), try String(contentsOf: folder.appendingPathComponent(f), encoding: .utf8)))
    }
    SiteIcons.shared.backend = DemoBackend(wordDelay: 0)
    for width in [567, 900, 1400] as [CGFloat] {
      for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        for (i, answer) in answers.enumerated() {
          let h = ChatListTests.Harness(width: width, height: 2_600)
          h.window.appearance = NSAppearance(named: look)
          h.window.backgroundColor = .windowBackgroundColor
          let m = Message(id: Int64(9_200 + i), chatId: ChatListTests.chat.id, role: "assistant", text: answer.1, date: 1_800_000_000)
          await h.show([m], request: ScrollRequest(message: nil, animated: false))
          if i == 0 { try? await Task.sleep(nanoseconds: 300_000_000) }
          let view = h.list.container, size = view.bounds.size
          let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
          rep.size = size
          // On the page the messages stand on: the list itself has no background.
          NSGraphicsContext.saveGraphicsState()
          NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
          h.window.appearance?.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: size).fill()
          }
          NSGraphicsContext.restoreGraphicsState()
          view.cacheDisplay(in: view.bounds, to: rep)
          #expect(rep.colorAt(x: 2, y: 2)?.alphaComponent == 1)
          try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(answer.0)-\(Int(width))-\(name).png"))
        }
      }
    }
    // Scrolling: every step's layout and drawing on the main thread, in a long chat with a drawing in every fourth reply.
    for (name, text) in [("with drawings", { $0 }), ("the same without", { Markdown.words($0) })] as [(String, (String) -> String)] {
      let h = ChatListTests.Harness(width: 820, height: 900)
      let messages = ChatListTests.messages(200).map { m in var m = m; m.text = text(m.text); return m }
      await h.show(messages, request: ScrollRequest(message: nil, animated: false))
      let rep = try #require(h.list.container.bitmapImageRepForCachingDisplay(in: h.list.container.bounds))
      var costs: [Double] = []
      var y = h.list.benchRange.upperBound
      while y > h.list.benchRange.lowerBound {
        let t = CACurrentMediaTime()
        h.list.benchScroll(to: y)
        h.list.container.layoutSubtreeIfNeeded()
        h.list.container.cacheDisplay(in: h.list.container.bounds, to: rep)
        costs.append((CACurrentMediaTime() - t) * 1000)
        y -= 66
      }
      costs.sort()
      print("drawings: scrolled \(name), \(costs.count) steps, ms a step with the whole view painted each time: median \(costs[costs.count / 2]), 99% \(costs[costs.count * 99 / 100]), worst \(costs.last!)")
    }
  }
}
