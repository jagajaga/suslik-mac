import AppKit
import Foundation
import Testing
import TGUIKit
import SuslikKit
@testable import Suslik

/// The blank chat (owner, 2026-11-16, "still bug!!!"): every message's text invisible, bubbles drawn empty. A row's
/// text view adopts a layout made off the main thread; it must keep drawing it whatever AppKit does to its text system.
@MainActor
@Suite(.serialized) struct BlankTextTests {
  static func layout(_ i: Int = 1) -> TextLayout {
    TextLayout.make(TextSpec(message: ChatListTests.messages(4)[i], scale: 1, loaded: []), width: 420, images: [:])
  }

  /// Pixels the view draws (its own drawing, as AppKit draws it into its layer).
  static func ink(_ v: NSView) -> Int {
    guard v.bounds.width >= 1, v.bounds.height >= 1, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return 0 }
    v.cacheDisplay(in: v.bounds, to: rep)
    var n = 0
    for x in 0..<rep.pixelsWide { for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 { n += 1 } }
    return n
  }

  static func view(for layout: TextLayout) -> MessageTextView {
    let v = MessageTextView(frame: NSRect(origin: .zero, size: layout.size))
    SelectableText.configure(v)
    return v
  }

  /// The cause: a text view is born with a text system of its own; swapped for the layout's, the old one went away
  /// through the autorelease pool and its container's dealloc cleared the view's (the adopted) container. Reproduced
  /// every time by draining a pool after adopting.
  @Test func adoptedTextSurvivesTheViewsOwnTextSystemGoingAway() {
    let layout = BlankTextTests.layout()
    let refusals = TextDiagnostics.shared.refusals
    var v: MessageTextView!
    autoreleasepool {
      v = BlankTextTests.view(for: layout)
      v.adopt(layout)
    }
    #expect(v.textContainer === layout.container)
    #expect(layout.container.textView === v)
    #expect(BlankTextTests.ink(v) > 200)
    // The view's own text system was let go before the swap: going away, it had no text view to clear.
    #expect(TextDiagnostics.shared.refusals == refusals)
  }

  /// AppKit clearing an adopted container (a container's dealloc, another view taking it outside adopt) is refused.
  @Test func appKitCannotTakeAnAdoptedContainerAway() {
    let layout = BlankTextTests.layout()
    let v = BlankTextTests.view(for: layout)
    v.adopt(layout)
    v.textContainer = nil
    #expect(v.textContainer === layout.container)
    #expect(BlankTextTests.ink(v) > 200)
  }

  /// "Already adopted" is what the view really holds: a row set again with a layout it lost takes it back.
  @Test func adoptingAgainRepairsALostContainer() {
    let layout = BlankTextTests.layout()
    let v = BlankTextTests.view(for: layout)
    v.adopt(layout)
    v.dropContainerForTesting()
    #expect(v.textContainer == nil)
    v.adopt(layout)
    #expect(v.textContainer === layout.container)
    #expect(BlankTextTests.ink(v) > 200)
  }

  /// A second text view showing a layout a visible one shows gets a copy: the visible one keeps drawing.
  @Test func aVisibleRowIsNotRobbedOfItsText() {
    let layout = BlankTextTests.layout()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    let a = BlankTextTests.view(for: layout), b = BlankTextTests.view(for: layout)
    window.contentView?.addSubview(a)
    window.contentView?.addSubview(b)
    a.adopt(layout)
    b.adopt(layout)
    #expect(a.textContainer === layout.container)
    #expect(layout.container.textView === a)
    #expect(b.shows(layout))
    #expect(b.textContainer !== layout.container)
    #expect(BlankTextTests.ink(a) > 200)
    #expect(BlankTextTests.ink(b) > 200)
    // A view off screen (a row waiting to be reused) is taken over as before: no copy.
    let c = BlankTextTests.view(for: layout)
    a.removeFromSuperview()
    c.adopt(layout)
    #expect(c.textContainer === layout.container)
  }

  /// A selection is cleared only on screen (clearing off screen asked an empty table for its row: the 0.1.88 crash);
  /// one left by an earlier text is cleared once the view is back in a window.
  @Test func aSelectionOffScreenIsClearedOnceOnScreen() {
    let a = BlankTextTests.layout(1), b = BlankTextTests.layout(3)
    let v = BlankTextTests.view(for: a)
    v.adopt(a)
    v.setSelectedRange(NSRange(location: 0, length: 4))
    v.adopt(b)
    #expect(v.shows(b))
    #expect(v.selectedRange().length == 4)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView?.addSubview(v)
    #expect(v.selectedRange().length == 0)
  }

  /// Before drawing, a view that lost its adopted container takes it back, and says so.
  @Test func drawingRepairsALostContainerAndReportsIt() {
    let layout = BlankTextTests.layout()
    let v = BlankTextTests.view(for: layout)
    v.adopt(layout)
    v.dropContainerForTesting()
    let before = TextDiagnostics.shared.findings
    v.viewWillDraw()
    #expect(v.textContainer === layout.container)
    #expect(TextDiagnostics.shared.findings == before + 1)
  }

  /// The list's self-check: rows on screen not drawing their text (lost container, a layout replaced without the row
  /// placed again) are placed again, and the finding is written to the diagnostics log.
  @Test func listSelfCheckRepairsAndLogs() async throws {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-text-\(UUID().uuidString)/text-draw.log")
    TextDiagnostics.shared.url = log
    let h = ChatListTests.Harness(width: 900, height: 900)
    let messages = ChatListTests.messages(30).map { var m = $0; m.attachments = []; return m }
    await h.show(messages, request: ScrollRequest(message: nil, animated: false))
    var rows: [MessageRowView] = []
    h.list.table.enumerateVisibleViews(with: { if let r = $0 as? MessageRowView, r.textProblem() == nil, (r.item as? MessageItem)?.text != nil { rows.append(r) } })
    #expect(rows.count >= 3)
    #expect(h.list.checkVisibleText(reason: "test") == 0)
    // One loses its container, one shows a layout the item no longer has.
    rows[0].textView.dropContainerForTesting()
    let stale = rows[1].item as! MessageItem
    stale.text = stale.text!.copy()
    #expect(rows[0].textProblem() == "containerMismatch")
    #expect(rows[1].textProblem() == "staleLayout")
    #expect(h.list.checkVisibleText(reason: "test") == 2)
    #expect(rows.allSatisfy { $0.textProblem() == nil })
    #expect(BlankTextTests.ink(rows[0].textView) > 100)
    // Written off the main thread: once both problems are in.
    await until("both problems logged") {
      (try? String(contentsOf: log, encoding: .utf8)).map { $0.contains("\"containerMismatch\":1") && $0.contains("\"staleLayout\":1") } ?? false
    }
    let text = try String(contentsOf: log, encoding: .utf8)
    #expect(text.contains("\"containerMismatch\":1"))
    #expect(text.contains("\"staleLayout\":1"))
    #expect(text.contains("\"backingScale\""))
    let attrs = try FileManager.default.attributesOfItem(atPath: log.path)
    #expect((attrs[.posixPermissions] as? Int) == 0o666)
  }
}
