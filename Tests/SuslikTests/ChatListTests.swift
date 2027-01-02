import AppKit
import Foundation
import Testing
import TGUIKit
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The chat list (TGUIKit's TableView): layouts made off the main thread, heights kept per width, the reading place
/// kept, the end followed only while he is there; and what a row costs the main thread, in an offscreen window.
@MainActor
@Suite(.serialized) struct ChatListTests {
  nonisolated static let chat = Chat(id: DemoBackend.benchChatId, title: "Scroll benchmark")

  /// A list in an offscreen window, fed [messages] (all its layouts landed).
  @MainActor final class Harness {
    let store: Store
    let list: ChatListController
    let window: NSWindow
    var config: ChatListConfig

    init(width: CGFloat = 900, height: CGFloat = 700) {
      _ = NSApplication.shared
      store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0),
                    outbox: Outbox(url: nil))
      list = ChatListController(store: store)
      window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
      window.contentView = list.container
      list.container.frame = NSRect(x: 0, y: 0, width: width, height: height)
      list.container.layoutSubtreeIfNeeded()
      config = ChatListConfig(chat: ChatListTests.chat)
    }

    func show(_ messages: [Message], request: ScrollRequest? = nil) async {
      config.entries = Timeline.entries(messages, firstUnread: nil)
      config.lastReply = messages.last(where: { $0.fromBot })?.id
      if let request { config.scrollRequest = request }
      list.update(config, actions: ChatListActions(), environment: ChatEnvironment())
      await settle(count: messages.count)
    }

    /// Until the list holds [count] rows (a batch of layouts lands on the main queue) and no layout is in flight.
    func settle(count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
      await until("\(count) rows laid out", sourceLocation: sourceLocation) {
        list.rowCount == count && list.isIdle && !list.table.allItems.contains(where: { ($0 as? MessageItem)?.building == true })
      }
      list.container.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
    }

    var messageItems: [MessageItem] { list.table.allItems.compactMap { $0 as? MessageItem } }
    var clipY: CGFloat { list.table.clipView.bounds.minY }
    var documentHeight: CGFloat { list.table.view.frame.height }
    var atEnd: Bool { abs(list.table.clipView.bounds.maxY - (documentHeight + list.table.contentInsets.bottom)) < 1 }

    /// The row at the top of the view and how far its top is from the view's.
    func topRow() -> (Int64, CGFloat)? {
      let t = list.table.view
      let row = t.row(at: NSPoint(x: 1, y: clipY + 1))
      guard row >= 0, let it = list.table.item(at: row) as? MessageItem else { return nil }
      return (it.message.id, t.rect(ofRow: row).minY - clipY)
    }
  }

  nonisolated static func messages(_ n: Int) -> [Message] { DemoBackend.benchChat(count: n, now: 1_800_000_000) }

  // MARK: layouts

  /// The text laid out off the main thread is laid out as the text view would lay it out: the same height as AppKit
  /// measures the same document on the main thread.
  @Test func layoutOffMainMatchesTheTextView() async {
    let specs = ChatListTests.messages(12).map { TextSpec(message: $0, scale: 1, loaded: []) }
    let width: CGFloat = 640
    let made = await Task.detached { Unchecked(TextLayout.make(specs.map { ($0, width) }, images: [:])) }.value.value
    for (spec, layout) in zip(specs, made) {
      let doc = TextLayout.document(spec, width: width, images: [:])
      let measured = SelectableText.measure(doc, width: layout.size.width)
      #expect(abs(layout.size.height - ceil(measured.height)) < 1, "\(spec.text.prefix(30))")
      if !spec.fromBot { #expect(layout.size.width <= width) }
    }
  }

  /// A row's height comes from its layout, kept for its width: asking again is free, a new width lays it out again.
  @Test func heightsAreKeptPerWidth() async {
    let h = Harness()
    // Without pictures: a picture arriving lays its message out again.
    let messages = ChatListTests.messages(40).map { var m = $0; m.attachments = []; return m }
    await h.show(messages)
    #expect(h.list.rowCount == 40)
    let items = h.messageItems
    // Laid out once each, off the main thread (the batch), none again on it.
    #expect(items.allSatisfy { $0.layouts <= 1 })
    let before = items.map(\.geometry.height)
    for it in items { _ = it.makeSize(900, oldWidth: 900) }
    #expect(items.map(\.layouts).allSatisfy { $0 <= 1 })
    #expect(items.map(\.geometry.height) == before)
    // A narrower list: text wraps more, rows grow.
    // A narrower list: rows in view laid out at once, the others off the main thread; text wraps more, rows grow.
    h.list.container.frame.size.width = 520
    h.list.container.layoutSubtreeIfNeeded()
    await until("every row laid out again") { items.allSatisfy { $0.text == nil || $0.layouts >= 2 } }
    await h.settle(count: 40)
    let narrow = ListMetrics(rowWidth: h.list.table.frame.width, selecting: false)
    for (it, old) in zip(items, before) {
      guard let t = it.text else { continue }
      #expect(abs(t.width - narrow.textWidth(fromBot: it.message.fromBot)) < 0.5)
      #expect(it.layouts == 2)
      // (A picture drawn in an answer is lower in a narrower column: DrawingInChatTests.)
      if it.message.fromBot, !it.message.text.contains("```view") { #expect(it.geometry.height >= old) }
    }
    // The table's height is the rows' heights.
    let sum = h.list.table.allItems.reduce(CGFloat(0)) { $0 + ceil($1.height) }
    #expect(abs(sum - h.documentHeight) < 1)
  }

  // MARK: position

  /// The chat opens at its end; new text follows while he is there.
  @Test func followsTheEndOnlyWhileThere() async {
    let h = Harness()
    var messages = ChatListTests.messages(30)
    await h.show(messages, request: ScrollRequest(message: nil, animated: false))
    #expect(h.atEnd)
    // The reply grows (streaming): still at the end.
    messages[messages.count - 1].text += "\n\n" + String(repeating: "More words as they stream in. ", count: 40)
    await h.show(messages)
    #expect(h.atEnd)
    // He scrolls up to read: the reply grows again, what he reads does not move.
    h.list.benchScroll(to: h.clipY - 900)
    h.list.table.clipView.postsBoundsChangedNotifications = true
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: h.list.table.clipView)
    #expect(!h.list.following)
    let reading = h.topRow()
    messages[messages.count - 1].text += "\n\n" + String(repeating: "Even more words. ", count: 60)
    await h.show(messages)
    #expect(!h.atEnd)
    #expect(h.topRow()?.0 == reading?.0)
    #expect(abs((h.topRow()?.1 ?? 0) - (reading?.1 ?? 0)) < 1)
  }

  /// An earlier page arrives above what he reads: the same message stays at the same place.
  @Test func earlierPageKeepsThePlace() async {
    let h = Harness()
    let all = ChatListTests.messages(120)
    await h.show(Array(all.suffix(50)), request: ScrollRequest(message: all[100].id, anchor: .top, animated: false))
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: h.list.table.clipView)
    let reading = h.topRow()
    #expect(reading != nil)
    await h.show(all)
    #expect(h.list.rowCount == 120)
    #expect(h.topRow()?.0 == reading?.0)
    #expect(abs((h.topRow()?.1 ?? 0) - (reading?.1 ?? 0)) < 1)
  }

  /// A jump (favourites, search, a reply's header) brings the message into the middle of the view.
  @Test func jumpCentresTheMessage() async {
    let h = Harness()
    let all = ChatListTests.messages(80)
    await h.show(all, request: ScrollRequest(message: nil, animated: false))
    let target = all[20].id
    await h.show(all, request: ScrollRequest(message: target, anchor: .center, animated: false))
    let row = h.list.table.index(hash: AnyHashable(target))!
    let rect = h.list.table.view.rect(ofRow: row)
    let visible = h.list.table.clipView.bounds
    #expect(rect.intersects(visible))
    #expect(abs(rect.midY - (visible.minY + (visible.height - h.list.table.contentInsets.bottom) / 2)) < 2)
  }

  // MARK: looks

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter snapshots`: the list drawn offscreen at two widths, light and dark, as
  /// PNGs (its layers rendered: no window server, so no glass), to look at without a screen session.
  @Test func snapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [CGFloat(760), 1400] {
        let h = Harness(width: width, height: 900)
        h.window.appearance = NSAppearance(named: look)
        var messages = ChatListTests.messages(24)
        messages[5].favourite = true
        await h.show(messages, request: ScrollRequest(message: nil, animated: false))
        // The pictures arrive and their messages are laid out again.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await h.settle(count: messages.count)
        try render(h, to: "\(dir)/\(name)-\(Int(width))-end.png")
        h.config.highlighted = messages[15].id
        h.config.selected = [messages[13].id, messages[14].id]
        await h.show(messages, request: ScrollRequest(message: messages[13].id, anchor: .top, animated: false))
        try render(h, to: "\(dir)/\(name)-\(Int(width))-select.png")
        h.config.selected = nil
        h.config.highlighted = nil
        await h.show(messages, request: ScrollRequest(message: messages[0].id, anchor: .top, animated: false))
        try render(h, to: "\(dir)/\(name)-\(Int(width))-top.png")
      }
    }
  }

  private func render(_ h: Harness, to path: String) throws {
    h.list.container.layoutSubtreeIfNeeded()
    h.window.displayIfNeeded()
    let view = h.list.container
    let scale: CGFloat = 2
    let size = view.bounds.size
    guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    ctx.scaleBy(x: scale, y: scale)
    h.window.effectiveAppearance.performAsCurrentDrawingAppearance {
      ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
      ctx.fill(CGRect(origin: .zero, size: size))
    }
    view.layer?.render(in: ctx)
    guard let image = ctx.makeImage() else { return }
    let rep = NSBitmapImageRep(cgImage: image)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }

  // MARK: main-thread cost

  /// What scrolling costs the main thread per row coming into view (adopting its laid-out text, placing its parts),
  /// in an offscreen window: its own CPU time (MessageRowView.setupTime), so other work on a busy Mac does not count.
  /// Reported, and kept well under a frame.
  @Test func rowSetupCost() async {
    let h = Harness(width: 1100, height: 800)
    await h.show(ChatListTests.messages(300), request: ScrollRequest(message: nil, animated: false))
    let (t0, n0, s0) = (MessageRowView.setupTime, MessageRowView.setups, ChatListController.syncLayouts)
    MessageRowView.slowest = 0
    let range = h.list.benchRange
    var y = range.upperBound
    var frames: [Double] = []
    while y > range.lowerBound {
      y -= 120
      let start = CACurrentMediaTime()
      h.list.benchScroll(to: y)
      h.list.container.layoutSubtreeIfNeeded()
      h.window.displayIfNeeded()
      frames.append(CACurrentMediaTime() - start)
    }
    let setups = MessageRowView.setups - n0
    let perRow = (MessageRowView.setupTime - t0) * 1000 / Double(max(1, setups))
    let s = frames.sorted()
    let p95 = s[Int(Double(s.count - 1) * 0.95)] * 1000
    print("chat list: \(setups) row set-ups, \(String(format: "%.3f", perRow)) ms/row on the main thread (slowest \(String(format: "%.2f", MessageRowView.slowest * 1000)) ms); scroll step (120 pt, layout + display) p50 \(String(format: "%.2f", s[s.count / 2] * 1000)) ms, p95 \(String(format: "%.2f", p95)) ms, max \(String(format: "%.2f", s.last! * 1000)) ms; main-thread text layouts \(ChatListController.syncLayouts - s0)")
    #expect(setups > 0)
    #expect(ChatListController.syncLayouts - s0 == 0)
    #expect(perRow < 8)
  }
}

/// The activity card under the last message ("Thinking…", "Wait for merge completion") sits in the message column.
@MainActor
@Suite(.serialized) struct ActivityCardPlacementTests {
  /// The row is set while it is still narrow, then gets its real width (owner, "bug of elements": the card
  /// stayed at the narrow row's place, left of the column). At each width the card is where the column is.
  @Test func theCardFollowsTheRowsWidth() async throws {
    let h = ChatListTests.Harness(width: 567, height: 700)
    h.config.thinking = Activity(chatId: ChatListTests.chat.id, runId: "r", phase: "working", active: true, startedAt: 0, steps: [])
    await h.show(ChatListTests.messages(3))
    for width in [567, 900, 1400, 2057] as [CGFloat] {
      h.window.setContentSize(NSSize(width: width, height: 700))
      h.list.container.frame = NSRect(x: 0, y: 0, width: width, height: 700)
      h.list.container.layoutSubtreeIfNeeded()
      h.window.displayIfNeeded()
      let row = try #require(h.list.table.viewNecessary(at: h.list.table.count - 1) as? BottomRowView)
      let m = ListMetrics(rowWidth: row.bounds.width, selecting: false)
      #expect(row.bounds.width == h.list.table.frame.width, "width \(width)")
      #expect(row.cardFrameForTesting?.minX == m.contentX, "width \(width)")
      #expect(row.cardFrameForTesting?.width == m.contentWidth, "width \(width)")
    }
  }
}

/// Accessibility inside the column-less TGUIKit table: asking any view in a row for its parent must not throw (it did:
/// "index 0 beyond bounds for empty array" from AppKit's table cell mock, crashing the app in 0.1.88 and 0.1.92).
@MainActor
@Suite(.serialized) struct RowAccessibilityTests {
  @Test func everyViewInARowHasAParent() async throws {
    let h = ChatListTests.Harness(width: 900, height: 700)
    h.config.thinking = Activity(chatId: ChatListTests.chat.id, runId: "r", phase: "working", active: true, startedAt: 0, steps: [])
    await h.show(ChatListTests.messages(6))
    var rows = 0, views = 0
    for i in 0..<h.list.table.count {
      guard let row = h.list.table.viewNecessary(at: i) as? ChatRowView else { continue }
      rows += 1
      #expect(row.subviews.count == 1, "a row's views live in its content view")
      func walk(_ v: NSView) {
        views += 1
        _ = v.accessibilityParent()
        v.subviews.forEach(walk)
      }
      row.contentSubviews.forEach(walk)
    }
    #expect(rows > 0)
    #expect(views > rows)
  }
}

/// The connection is told in the window's subtitle, only when something is wrong.
@Suite struct ConnectionStatusTests {
  @Test func saysOnlyWhatIsWrong() {
    #expect(ConnectionStatus.text(live: true, bot: true) == nil)
    #expect(ConnectionStatus.text(live: true, bot: false) == String(localized: "Bot offline"))
    #expect(ConnectionStatus.text(live: false, bot: false) == String(localized: "Connecting…"))
  }
}

/// Show in Finder puts a chat's file in Downloads (a folder here) under its own name, never over a different file,
/// and shows the same copy again instead of making another.
@Suite struct SaveToDownloadsTests {
  @Test func namesAndDedupes() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let cache = root.appendingPathComponent("cache"), downloads = root.appendingPathComponent("Downloads")
    try fm.createDirectory(at: cache, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let a = cache.appendingPathComponent("report.pdf")
    try Data("one".utf8).write(to: a)
    let first = try FileActions.saveToDownloads(a, folder: downloads)
    #expect(first.lastPathComponent == "report.pdf")
    #expect(try FileActions.saveToDownloads(a, folder: downloads) == first, "the same file is shown again, not copied twice")
    try Data("two".utf8).write(to: a)
    let second = try FileActions.saveToDownloads(a, folder: downloads)
    #expect(second.lastPathComponent == "report 2.pdf", "a different file never overwrites")
    #expect(try String(contentsOf: first, encoding: .utf8) == "one")
  }
}

/// Clicking a file opens that file in Quick Look: a message's text view (in the responder chain) must never take the
/// panel over with a link of its own (it showed "suslik://meeting/…" instead of the PDF, 2026-11-17).
@MainActor
@Suite struct QuickLookOwnershipTests {
  @Test func messageTextNeverControlsQuickLook() {
    _ = NSApplication.shared
    #expect(MessageTextView(frame: .zero).acceptsPreviewPanelControl(nil) == false)
  }
}

/// ⌘V of a picture attaches it (owner: "I still can't paste images in chat"): a screenshot, a browser's
/// "Copy Image" (picture plus its address), a Finder file; real text stays text. (Clipboard contents are given
/// directly: the Mac's ssh session where tests run has no pasteboard.)
@MainActor
@Suite struct PasteImageTests {
  private var png: Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:])!
  }
  private var tmp: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

  @Test func screenshotAttachesAsPNG() throws {
    let c = PasteContent(image: png)
    #expect(c.attaches)
    let url = try #require(c.attachments(dir: tmp)?.first)
    #expect(url.pathExtension == "png")
    #expect(NSImage(contentsOf: url) != nil)
  }

  @Test func tiffFromAnotherAppAttaches() {
    #expect(PasteContent(image: NSImage(data: png)!.tiffRepresentation!).attachments(dir: tmp) != nil)
  }

  @Test func browserCopyImageWithItsAddressAttaches() {
    let c = PasteContent(image: png, text: "https://example.com/cat.png")
    #expect(c.attaches)
    #expect(c.attachments(dir: tmp) != nil)
  }

  @Test func textWithAPictureOfItselfStaysText() {
    let c = PasteContent(image: png, text: "Revenue Q3 1,200")
    #expect(!c.attaches)
    #expect(c.attachments(dir: tmp) == nil)
  }

  @Test func finderFilesAttachAsThemselves() {
    let f = URL(fileURLWithPath: "/tmp/report.pdf")
    #expect(PasteContent(files: [f]).attachments() == [f])
  }

  @Test func theComposerAttachesOnPasteAndOffersPaste() {
    _ = NSApplication.shared
    let tv = ComposerTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
    let content = PasteContent(image: png)
    tv.clipboard = { content }
    var got: [URL] = []
    tv.attach = { got = $0 }
    let item = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    #expect(tv.validateUserInterfaceItem(item), "Edit > Paste is offered for a picture")
    tv.paste(nil)
    #expect(got.count == 1)
    #expect(tv.string.isEmpty)
  }
}

/// ⌫ on a selected chat archives it, as in Mail (owner); several selected: all of them; in Archive: nothing.
@MainActor
@Suite struct BackspaceArchivesTests {
  @Test func backspaceArchivesTheSelection() {
    #expect(SidebarView.archiveOnDelete(place: .all, chosen: [], selection: 7) == [7])
    #expect(SidebarView.archiveOnDelete(place: .all, chosen: [1, 2, 3], selection: 1) == [1, 2, 3])
    #expect(SidebarView.archiveOnDelete(place: .archive, chosen: [], selection: 7) == nil)
    #expect(SidebarView.archiveOnDelete(place: .all, chosen: [], selection: nil) == nil)
  }
}

/// Everything in a message can be selected, tables included (owner: "I must be able to select anything.
/// Now I can't select things in the table").
///
/// The tables were at the bottom of a long reply, and the bottom of a long reply could not be pressed: TGUIKit's rows do
/// not resize their subviews, so a row's content kept the size of the first message the row was made for, and a press
/// below it (or right of it, in a window made wider) reached the row, not the text. Each test here shows the reply the
/// way that happens: in a row first made for a short message, in a window first narrower.
@MainActor
@Suite(.serialized) struct TableSelectionTests {
  static let table = "| Project | Language | Repo |\n|---|---|---|\n| qpdf | C++ | github.com/qpdf/qpdf |\n| pypdf | Python | github.com/py-pdf/pypdf |"
  static let reply = (1...12).map { "Paragraph \($0) of a long reply, before what it lists." }.joined(separator: "\n\n")
    + "\n\nIntro line.\n\n" + table + "\n\nAfter the table."
  /// A table too wide for a narrow window: stacked there ("Header: value"), in columns in a wider one.
  static let wide = "Intro line.\n\n| Tool | What it does | Where |\n|---|---|---|\n"
    + "| qpdf | Rewrites, decrypts and linearizes PDF files from the command line | github.com/qpdf/qpdf |\n"
    + "| pdf.js | Renders PDF pages in the browser with canvas and text layers | github.com/mozilla/pdf.js |\n\nAfter the table."

  /// [text] as the bot's reply in an offscreen window [width] wide, in a row first made for a short message in a
  /// narrower window; its text view.
  static func shown(_ text: String = TableSelectionTests.reply, width: CGFloat) async throws -> (ChatListTests.Harness, MessageTextView) {
    let h = ChatListTests.Harness(width: 500, height: 900)
    await h.show([Message(id: 1, chatId: ChatListTests.chat.id, role: "assistant", text: "Short.", date: 1_800_000_000)])
    await h.show([Message(id: 2, chatId: ChatListTests.chat.id, role: "assistant", text: text, date: 1_800_000_100)])
    h.window.setContentSize(NSSize(width: width, height: 900))
    h.list.container.frame = NSRect(x: 0, y: 0, width: width, height: 900)
    await h.settle(count: 1)
    // Ordered in: an offscreen window that never was is not given a press.
    h.window.makeKeyAndOrderFront(nil)
    let row = try #require((0..<h.list.table.count).lazy.compactMap { h.list.table.viewNecessary(at: $0) as? MessageRowView }.first)
    return (h, row.textView)
  }

  /// Where [word] first is in the text.
  static func range(_ tv: MessageTextView, _ word: String) -> NSRange { (tv.textStorage!.string as NSString).range(of: word) }

  /// In the window: 1 point inside the left edge of [word]'s first letter (or the right edge of its last), half a line down.
  static func point(_ tv: MessageTextView, _ word: String, end: Bool = false) -> NSPoint {
    let r = range(tv, word)
    let i = end ? NSMaxRange(r) - 1 : r.location
    let g = tv.layoutManager!.glyphRange(forCharacterRange: NSRange(location: i, length: 1), actualCharacterRange: nil)
    var rect = tv.layoutManager!.boundingRect(forGlyphRange: g, in: tv.textContainer!)
    rect.origin.x += tv.textContainerOrigin.x
    rect.origin.y += tv.textContainerOrigin.y
    return tv.convert(NSPoint(x: end ? rect.maxX - 1 : rect.minX + 1, y: rect.midY), to: nil)
  }

  nonisolated static func mouse(_ t: NSEvent.EventType, _ p: NSPoint, _ clicks: Int, window: Int) -> NSEvent {
    NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                       windowNumber: window, context: nil, eventNumber: 0, clickCount: clicks, pressure: t == .leftMouseUp ? 0 : 1)!
  }

  /// A press at [a] (in the window) dragged to [b] and let go, [clicks] times in a row, as AppKit's tracking loop reads
  /// it. A press that has not returned after `waitLimit` (60 s) ends the run (a crash, with the reason): a regression fails
  /// instead of hanging. (A release posted late does not reach a tracking loop blocked in the event queue.)
  ///
  /// The drag and the release wait in the event queue for the text view's tracking loop. Posting an event also stops the
  /// main run loop (to wake it); a stop nobody took later ended this test process's own main loop, mid-test, with exit
  /// status 0 and no result. So the events are posted inside a run of the loop of their own (in a mode of its own: the
  /// other suites' work does not run inside it), which that stop ends. Afterwards the current event is no longer a mouse
  /// event: the list reads a scroll during one as his (ChatListController.scrollIsHis).
  static func press(_ window: NSWindow, from a: NSPoint, to b: NSPoint, clicks: Int = 1) {
    final class State: @unchecked Sendable { var done = false; let lock = NSLock() }
    let state = State()
    let number = window.windowNumber
    nonisolated(unsafe) let app = NSApp!
    let limit = Double(waitLimit.components.seconds)
    DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
      guard state.lock.withLock({ !state.done }) else { return }
      FileHandle.standardError.write("TableSelectionTests: a press in a message did not return in \(Int(limit)) seconds\n".data(using: .utf8)!)
      abort()
    }
    let mode = CFRunLoopMode("SuslikTestsPress" as CFString)
    CFRunLoopPerformBlock(CFRunLoopGetMain(), mode.rawValue) {
      for n in 1...clicks {
        if a != b {
          app.postEvent(mouse(.leftMouseDragged, NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), n, window: number), atStart: false)
          app.postEvent(mouse(.leftMouseDragged, b, n, window: number), atStart: false)
        }
        app.postEvent(mouse(.leftMouseUp, b, n, window: number), atStart: false)
        window.sendEvent(mouse(.leftMouseDown, a, n, window: number))
      }
      state.lock.withLock { state.done = true }
    }
    while !state.lock.withLock({ state.done }) { _ = CFRunLoopRunInMode(mode, 0.05, true) }
    while NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) != nil {}
    let idle = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                  context: nil, subtype: 0, data1: 0, data2: 0)!
    CFRunLoopPerformBlock(CFRunLoopGetMain(), mode.rawValue) {
      app.postEvent(idle, atStart: true)
      _ = app.nextEvent(matching: .applicationDefined, until: .distantPast, inMode: .default, dequeue: true)
    }
    _ = CFRunLoopRunInMode(mode, 0.05, true)
  }

  /// Every word of the table and of the reply's last line, at both ends: a press there reaches the text view.
  @Test(arguments: [567, 900, 1400, 2057] as [CGFloat]) func everyWordIsUnderAPress(width: CGFloat) async throws {
    let (h, tv) = try await Self.shown(width: width)
    let content = h.window.contentView!
    for word in ["Project", "Language", "Repo", "qpdf", "C++", "github.com/qpdf/qpdf", "pypdf", "Python", "github.com/py-pdf/pypdf", "After", "table."] {
      for end in [false, true] {
        let p = Self.point(tv, word, end: end)
        #expect(content.bounds.contains(content.convert(p, from: nil)), "\(word) at \(width): in the window")
        let hit = content.hitTest(content.convert(p, from: nil))
        #expect(hit === tv, "\(word) at \(width): a press reaches the text, got \(hit.map { "\(type(of: $0))" } ?? "nothing")")
      }
    }
  }

  /// A drag selects what it runs over: in a cell, from the text into the table, out of it, across cells; the list
  /// stays where it is.
  @Test(arguments: [567, 900, 1400, 2057] as [CGFloat]) func draggingSelects(width: CGFloat) async throws {
    let (h, tv) = try await Self.shown(width: width)
    let drags: [(String, String, String)] = [
      ("Intro", "line.", "Intro line."),
      ("qpdf", "qpdf", "qpdf"),
      ("github.com/py-pdf/pypdf", "github.com/py-pdf/pypdf", "github.com/py-pdf/pypdf"),
      ("Intro", "C++", "Intro line.\nProject\tLanguage\tRepo\nqpdf\tC++"),
      ("pypdf", "table.", "pypdf\tPython\tgithub.com/py-pdf/pypdf\nAfter the table."),
      ("qpdf", "Python", "qpdf\tC++\tgithub.com/qpdf/qpdf\npypdf\tPython"),
      ("Language", "github.com/qpdf/qpdf", "Language\tRepo\nqpdf\tC++\tgithub.com/qpdf/qpdf"),
    ]
    for (from, to, want) in drags {
      tv.setSelectedRange(NSRange(location: 0, length: 0))
      let y = h.clipY
      Self.press(h.window, from: Self.point(tv, from), to: Self.point(tv, to, end: true))
      let a = Self.range(tv, from), b = Self.range(tv, to)
      #expect(tv.selectedRange() == NSRange(location: a.location, length: NSMaxRange(b) - a.location), "\(from)→\(to) at \(width): \(tv.selectedRange())")
      #expect(tv.selected == want, "\(from)→\(to) at \(width)")
      #expect(h.clipY == y, "\(from)→\(to) at \(width): the list moved")
    }
  }

  /// A double-click in a cell selects its word; a triple-click, the cell.
  @Test(arguments: [567, 900, 1400, 2057] as [CGFloat]) func clickingInACellSelects(width: CGFloat) async throws {
    let (h, tv) = try await Self.shown(width: width)
    for (clicks, word, want) in [(2, "Python", "Python"), (2, "github.com/py-pdf/pypdf", "github.com"), (3, "Python", "Python"), (3, "C++", "C++")] {
      tv.setSelectedRange(NSRange(location: 0, length: 0))
      let p = Self.point(tv, word)
      Self.press(h.window, from: p, to: p, clicks: clicks)
      #expect(tv.selected == want, "\(clicks) clicks on \(word) at \(width)")
    }
  }

  /// Copy takes a table as rows of tab-separated cells; Comment… and Reply with Quote take what Copy takes.
  @Test(arguments: [567, 2057] as [CGFloat]) func copyCommentAndQuoteATable(width: CGFloat) async throws {
    let (h, tv) = try await Self.shown(width: width)
    let a = Self.range(tv, "qpdf"), b = Self.range(tv, "github.com/py-pdf/pypdf")
    let want = "qpdf\tC++\tgithub.com/qpdf/qpdf\npypdf\tPython\tgithub.com/py-pdf/pypdf"
    Self.press(h.window, from: Self.point(tv, "qpdf"), to: Self.point(tv, "github.com/py-pdf/pypdf", end: true))
    #expect(tv.selectedRange() == NSRange(location: a.location, length: NSMaxRange(b) - a.location))
    #expect(tv.selected == want, "what Copy writes as text")
    // A session with a pasteboard server (not an ssh one): what Copy (⌘C) puts there.
    let board = NSPasteboard(name: NSPasteboard.Name("suslik-tests-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    board.clearContents()
    if board.setString("probe", forType: .string) {
      #expect(tv.writeSelection(to: board, types: [.string, .rtf]))
      #expect(board.string(forType: .string) == want)
      #expect(board.data(forType: .rtf) != nil, "rich text keeps the table")
    }

    var comment: String?, quote: String?
    tv.actions = TextActions(comment: { comment = $0 }, quote: { quote = $0 })
    let click = NSEvent.mouseEvent(with: .rightMouseDown, location: Self.point(tv, "Python"), modifierFlags: [], timestamp: 0,
                                   windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    let menu = try #require(tv.menu(for: click))
    for (name, got) in [("commentOnSelection", { comment }), ("replyWithQuote", { quote })] as [(String, () -> String?)] {
      let item = try #require(menu.items.first { $0.action == NSSelectorFromString(name) }, "\(name) is in the menu")
      NSApp.sendAction(item.action!, to: item.target, from: item)
      #expect(got() == want, "\(name) at \(width)")
    }
  }

  /// A table too wide for the window is stacked ("Header: value"), and its text selects as the rest does; in a wider
  /// window the same table in columns.
  @Test(arguments: [567, 900, 2057] as [CGFloat]) func aStackedTableSelects(width: CGFloat) async throws {
    let (h, tv) = try await Self.shown(Self.wide, width: width)
    let stacked = tv.textStorage!.string.contains("What it does: ")
    #expect(stacked == (width < 900), "stacked at \(width)")
    for (from, to) in [("qpdf", "github.com/mozilla/pdf.js"), ("Intro", "linearizes"), ("Renders", "table.")] {
      tv.setSelectedRange(NSRange(location: 0, length: 0))
      Self.press(h.window, from: Self.point(tv, from), to: Self.point(tv, to, end: true))
      let a = Self.range(tv, from), b = Self.range(tv, to)
      #expect(tv.selectedRange() == NSRange(location: a.location, length: NSMaxRange(b) - a.location), "\(from)→\(to) at \(width)")
      #expect(tv.selected.hasPrefix(from) && tv.selected.hasSuffix(to), "\(from)→\(to) at \(width): \(tv.selected.debugDescription)")
    }
  }
}

/// An opened step list keeps its height when new steps arrive (it was cut back to the closed card's, 2026-11-17).
@MainActor
@Suite struct OpenedCardHeightTests {
  @Test func newStepsNeverShrinkAnOpenedList() {
    #expect(BottomItem.cardsHeight(measured: 60, reported: 240) == 240)
    #expect(BottomItem.cardsHeight(measured: 80, reported: nil) == 80)
    #expect(BottomItem.cardsHeight(measured: 300, reported: 240) == 300)
  }
}

/// A card's text is copied as it reads: Markdown marks dropped (owner: "let me copy what is in the reply field").
@MainActor
@Suite struct CardCopyTests {
  @Test func copiesPlainText() {
    #expect(CardView.plainText("Hi! I'm **Alex**, see `Veil`.") == "Hi! I'm Alex, see Veil.")
  }
}
