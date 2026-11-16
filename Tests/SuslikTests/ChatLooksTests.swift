import AppKit
import Foundation
import Testing
import TGUIKit
import SuslikKit
@testable import Suslik

// What the Looks captures showed wrong in the chat's list, each held to what he sees (visual QA, 2026-11-16).

/// His own message scrolls the list to its end smoothly; the bot's activity card and the first words of its reply
/// arrive while that scroll is still on its way (Looks run 43946103820, 2-thinking and 3-answered: the reply streamed
/// in under the composer, out of sight). The end reached is the end as it is by then, and the list keeps following.
@MainActor
@Suite(.serialized) struct FollowAfterSendTests {
  @Test func theEndThatMovedDuringTheScrollIsStillFollowed() async throws {
    for width in [567, 900, 1400] as [CGFloat] {
      let h = ChatListTests.Harness(width: width, height: 700)
      var messages = ChatListTests.messages(30)
      // The chat opened at its first unread reply, a little above the end (as the demo's first chat does).
      // (The nearest message from which the end is out of view.)
      for i in stride(from: 28, through: 10, by: -1) where h.list.following || h.list.rowCount == 0 {
        await h.show(messages, request: ScrollRequest(message: messages[i].id, anchor: .top, animated: false))
      }
      #expect(!h.list.following, "width \(width)")
      // He sends: his message, and the animated scroll to the end that ChatView asks for.
      var mine = Message(id: -1, chatId: ChatListTests.chat.id, role: "user", text: "How far along is the sample plan?", date: messages.last!.date + 60,
                         clientId: "follow-\(Int(width))")
      mine.delivery = "sending"
      messages.append(mine)
      await h.show(messages, request: ScrollRequest(message: nil, animated: true))
      // While that scroll runs the reply starts and grows.
      var reply = Message(id: 9_000, chatId: ChatListTests.chat.id, role: "assistant", text: "You wrote", date: mine.date + 1)
      reply.streaming = true
      messages.append(reply)
      await h.show(messages)
      messages[messages.count - 1].text += " " + String(repeating: "and the reply streams in as it is written. ", count: 30)
      await h.show(messages)
      // The scroll ends (TGUIKit's lasts 0.35 s).
      for _ in 0..<200 where h.list.table.clipView.isAnimateScrolling { try? await Task.sleep(nanoseconds: 10_000_000) }
      try? await Task.sleep(nanoseconds: 100_000_000)
      #expect(h.list.following, "width \(width)")
      #expect(h.atEnd, "width \(width)")
      // And more of the reply: still its end in view.
      messages[messages.count - 1].text += String(repeating: "More words. ", count: 80)
      await h.show(messages)
      #expect(h.atEnd, "width \(width)")
    }
  }
}

/// "New Messages" between its two lines: every letter drawn (the last one was cut: Looks run 43947106811, 1-chat at
/// 1728), and the lines as far from the words on the left as on the right.
@MainActor @Suite struct UnreadLineTests {
  @Test func theWordsFitAndSitInTheMiddle() {
    for width in [300, 487, 520.5, 812, 813, 1200] as [CGFloat] {
      let v = UnreadLineView(frame: NSRect(x: 0, y: 0, width: width, height: ListMetrics.captionLine))
      v.layoutSubtreeIfNeeded()
      let needed = v.label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100)).width
      #expect(v.label.frame.width >= needed, "width \(width): \(v.label.frame.width) for \(needed)")
      // Whole points: a label at a half point draws its text a pixel off and loses its last column.
      #expect(v.label.frame.minX == v.label.frame.minX.rounded(), "width \(width)")
      // Where the letters are (the cell's title rect), not where the label's box is.
      let text = v.label.cell!.titleRect(forBounds: v.label.bounds)
      let ink = (v.label.stringValue as NSString).size(withAttributes: [.font: v.label.font!]).width
      let textMinX = v.label.frame.minX + text.midX - ink / 2, textMaxX = v.label.frame.minX + text.midX + ink / 2
      let leftGap = textMinX - v.left.frame.maxX, rightGap = v.right.frame.minX - textMaxX
      #expect(abs(leftGap - rightGap) <= 1, "width \(width): \(leftGap) on the left, \(rightGap) on the right")
      #expect(leftGap >= 8 && leftGap <= 12, "width \(width): \(leftGap)")
      #expect(v.left.frame.minX == 0 && abs(v.right.frame.maxX - width) < 1, "width \(width)")
    }
  }
}

/// A link in his own message can be read on his bubble: white and underlined on the accent colour, where the accent
/// colour itself (a reply's link colour) left it invisible (Looks run 43953860867, 44-long-message).
@MainActor @Suite struct OwnLinkTests {
  @Test func aLinkInHisBubbleIsNotTheBubblesColour() {
    func view(_ role: String) -> MessageTextView {
      let m = Message(id: 1, chatId: 1, role: role, text: "The list: https://example.org/lists?sort=newest", date: 0)
      let v = MessageTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
      v.adopt(TextLayout.make(TextSpec(message: m, scale: 1, loaded: []), width: 400, images: [:]))
      return v
    }
    let mine = view("user"), reply = view("assistant")
    // The message has a link at all (else this checks nothing).
    var hasLink = false
    mine.textStorage?.enumerateAttribute(.link, in: NSRange(location: 0, length: mine.textStorage?.length ?? 0)) { v, _, _ in if v != nil { hasLink = true } }
    #expect(hasLink)
    #expect(mine.linkTextAttributes?[.foregroundColor] as? NSColor == NSColor.white)
    #expect(mine.linkTextAttributes?[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
    #expect(reply.linkTextAttributes?[.foregroundColor] as? NSColor == NSColor.controlAccentColor)
    // A row reused for the other side takes the other look.
    mine.adopt(reply.adopted!.copy())
    #expect(mine.linkTextAttributes?[.foregroundColor] as? NSColor == NSColor.controlAccentColor)
  }
}

/// A chat opened at its end is still at its end once its pictures, its widget and its cards have found their sizes
/// (Looks run 43953860867 at 1728: the last reply's action row sat under the composer in 14-answers, and a chat with
/// two pictures stopped well above its end in 15-suggestions).
@MainActor
@Suite(.serialized) struct StaysAtEndTests {
  @Test func theEndIsKeptWhileLateSizesArrive() async throws {
    let t = Date().timeIntervalSince1970
    let trip = try await DemoBackend(wordDelay: 0).messages(chatId: 102, before: nil, limit: 50).messages
    for (name, messages) in [("budget", DemoBackend.budgetChat(t)), ("trip", trip)] {
      for width in [420, 680, 1228] as [CGFloat] {
        let h = ChatListTests.Harness(width: width, height: 700)
        h.config.bottomInset = 62
        await h.show(messages, request: ScrollRequest(message: nil, animated: false))
        for _ in 0..<25 {
          try? await Task.sleep(nanoseconds: 100_000_000)
          h.list.container.layoutSubtreeIfNeeded()
          h.window.displayIfNeeded()
        }
        #expect(h.list.following, "\(name) at \(width)")
        #expect(h.atEnd, "\(name) at \(width): \(h.documentHeight + h.list.table.contentInsets.bottom - h.list.table.clipView.bounds.maxY) from the end")
      }
    }
  }

  /// The list is given its rows while the window's columns are still finding their widths: at the end before, at the
  /// end after, whichever way the width went.
  @Test func theEndIsKeptWhenTheWidthSettlesAfterTheRows() async throws {
    let t = Date().timeIntervalSince1970
    let trip = try await DemoBackend(wordDelay: 0).messages(chatId: 102, before: nil, limit: 50).messages
    for (name, messages) in [("budget", DemoBackend.budgetChat(t)), ("trip", trip)] {
      for (from, to) in [(567, 1228), (1228, 680), (300, 1228), (680, 2057)] as [(CGFloat, CGFloat)] {
        let h = ChatListTests.Harness(width: from, height: 900)
        h.config.bottomInset = 62
        await h.show(messages, request: ScrollRequest(message: nil, animated: false))
        h.window.setContentSize(NSSize(width: to, height: 900))
        h.list.container.frame = NSRect(x: 0, y: 0, width: to, height: 900)
        for _ in 0..<25 {
          try? await Task.sleep(nanoseconds: 100_000_000)
          h.list.container.layoutSubtreeIfNeeded()
          h.window.displayIfNeeded()
        }
        #expect(h.list.following, "\(name) from \(from) to \(to)")
        #expect(h.atEnd, "\(name) from \(from) to \(to): \(h.documentHeight + h.list.table.contentInsets.bottom - h.list.table.clipView.bounds.maxY) from the end")
      }
    }
  }

  /// The window made shorter or taller (or the chat given its final height a moment after its rows: under a review
  /// bar, in a window taller than the screen) is a new size, not him scrolling away: the end stays in view.
  @Test func theEndIsKeptWhenTheHeightChanges() async throws {
    for width in [567, 900, 1400] as [CGFloat] {
      let h = ChatListTests.Harness(width: width, height: 900)
      h.config.bottomInset = 62
      await h.show(ChatListTests.messages(30), request: ScrollRequest(message: nil, animated: false))
      #expect(h.atEnd, "width \(width)")
      for height in [640, 560, 980, 700] as [CGFloat] {
        h.window.setContentSize(NSSize(width: width, height: height))
        h.list.container.frame = NSRect(x: 0, y: 0, width: width, height: height)
        h.list.container.layoutSubtreeIfNeeded()
        h.window.displayIfNeeded()
        #expect(h.list.following, "width \(width), height \(height)")
        #expect(h.atEnd, "width \(width), height \(height): \(h.documentHeight + h.list.table.contentInsets.bottom - h.list.table.clipView.bounds.maxY) from the end")
      }
      // He scrolls up, then the height changes: he stays where he reads.
      h.list.benchScroll(to: h.clipY - 600)
      NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: h.list.table.clipView)
      #expect(!h.list.following)
      h.list.container.frame = NSRect(x: 0, y: 0, width: width, height: 640)
      h.list.container.layoutSubtreeIfNeeded()
      #expect(!h.list.following && !h.atEnd, "width \(width)")
    }
  }
}

/// Following the end while the bot's reply streams in, and only while he is there (owner: "when next text is appearing
/// — don't block the scroll"). At the end, every change of height keeps the end in view: words streaming in, a picture
/// arriving, a part of a row finding its height, AppKit bringing a view into sight (Looks run 43967703110: the window
/// made key again after a sheet scrolled a long reply to its first picture and the chat stopped following). Scrolled up,
/// the same changes never move what he reads, and nothing takes him back to the end.
@MainActor
@Suite(.serialized) struct FollowTheEndTests {
  /// He scrolls as a trackpad does: a live scroll by [dy] (negative: up).
  static func hisScroll(_ h: ChatListTests.Harness, by dy: CGFloat) {
    let t = h.list.table
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: t)
    t.clipView.scroll(to: NSPoint(x: 0, y: h.clipY + dy))
    t.reflectScrolledClipView(t.clipView)
    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: t)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: t)
  }

  static func fromEnd(_ h: ChatListTests.Harness) -> CGFloat {
    h.documentHeight + h.list.table.contentInsets.bottom - h.list.table.clipView.bounds.maxY
  }

  static func picture() -> NSImage {
    NSImage(size: NSSize(width: 800, height: 600), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
  }

  /// [it]'s bottom parts lay out [by] points taller than measured, as their SwiftUI view reports it, and [check] looks
  /// at the list then. The measurement is shared by every row with the same parts at that width (other tests' lists
  /// too, running alongside): it is put back before anything else runs on the main actor.
  static func partGrows(_ h: ChatListTests.Harness, _ it: MessageItem, from bottom: NSRect, by dy: CGFloat, check: () -> Void) {
    it.model.report?(.bottom, bottom.height + dy)
    h.list.container.layoutSubtreeIfNeeded()
    check()
    PartsMeasure.shared.correct(it.model, .bottom, width: bottom.width, height: bottom.height)
  }

  /// A layout started by a notification has landed.
  static func land(_ h: ChatListTests.Harness, _ count: Int) async {
    try? await Task.sleep(nanoseconds: 50_000_000)
    await h.settle(count: count)
  }

  @Test func theEndIsFollowedOnlyWhileHeIsThere() async throws {
    for width in [567, 900, 1400, 2057] as [CGFloat] {
      let w = "width \(Int(width))"
      let h = ChatListTests.Harness(width: width, height: 700)
      h.config.bottomInset = 62
      var messages = ChatListTests.messages(30)
      // An older reply with a picture still on its way (above where he will read), and the reply streaming in now with
      // one of its own.
      let older = "follow-older-\(Int(width))", newer = "follow-newer-\(Int(width))"
      if let i = messages.indices.dropLast(8).last(where: { messages[$0].fromBot }) {
        messages[i].attachments = [Attachment(fileId: older, name: "older.png", mimeType: "image/png", width: 800, height: 600)]
      }
      var reply = Message(id: 9_100, chatId: ChatListTests.chat.id, role: "assistant", text: "Here is", date: messages.last!.date + 60)
      reply.streaming = true
      messages.append(reply)
      await h.show(messages, request: ScrollRequest(message: nil, animated: false))
      #expect(h.list.following && h.atEnd, "\(w): \(FollowTheEndTests.fromEnd(h)) from the end on opening")

      // At the end. The reply streams in: every word keeps the end in view.
      for step in 0..<6 {
        messages[messages.count - 1].text += " " + String(repeating: "the next words of the plan as they are written, ", count: 6 + step * 4)
        if step == 2 { messages[messages.count - 1].text += "\n\n" }
        await h.show(messages)
        #expect(h.list.following && h.atEnd, "\(w), streamed step \(step): \(FollowTheEndTests.fromEnd(h)) from the end")
      }
      // Its picture arrives.
      messages[messages.count - 1].attachments = [Attachment(fileId: newer, name: "newer.png", mimeType: "image/png", width: 800, height: 600)]
      await h.show(messages)
      ChatImages.shared.put(FollowTheEndTests.picture(), for: newer)
      await FollowTheEndTests.land(h, messages.count)
      #expect(h.list.following && h.atEnd, "\(w), picture loaded: \(FollowTheEndTests.fromEnd(h)) from the end")
      // It is done: its action row appears; then a part of it finds a taller height than measured.
      messages[messages.count - 1].streaming = false
      await h.show(messages)
      #expect(h.list.following && h.atEnd, "\(w), reply done: \(FollowTheEndTests.fromEnd(h)) from the end")
      let last = try #require(h.messageItems.last)
      let bottom = try #require(last.geometry.bottom, "\(w): the finished reply has its action row")
      FollowTheEndTests.partGrows(h, last, from: bottom, by: 60) {
        #expect(h.list.following && h.atEnd, "\(w), a part grew: \(FollowTheEndTests.fromEnd(h)) from the end")
      }
      // AppKit brings the top of the reply into sight (no event of his): the end stays in view.
      let lastRow = h.list.table.view.rect(ofRow: last.index)
      h.list.table.view.scrollToVisible(NSRect(x: 0, y: lastRow.minY, width: 10, height: 10))
      #expect(h.list.following && h.atEnd, "\(w), AppKit scrolled: \(FollowTheEndTests.fromEnd(h)) from the end")

      // He scrolls up to read. Nothing takes him back, and what he reads stays where it is.
      FollowTheEndTests.hisScroll(h, by: -400)
      #expect(!h.list.following, "\(w): scrolled up")
      let reading = try #require(h.topRow(), "\(w)")
      func stays(_ what: String) {
        let now = h.topRow()
        #expect(!h.list.following && !h.atEnd, "\(w), \(what): back at the end")
        #expect(now?.0 == reading.0 && abs((now?.1 ?? 0) - reading.1) < 1,
                "\(w), \(what): reading \(reading), now \(String(describing: now))")
      }
      messages[messages.count - 1].streaming = true
      for step in 0..<3 {
        messages[messages.count - 1].text += " " + String(repeating: "and more words below what he reads, ", count: 10)
        await h.show(messages)
        stays("streamed step \(step)")
      }
      ChatImages.shared.put(FollowTheEndTests.picture(), for: older)
      await FollowTheEndTests.land(h, messages.count)
      stays("a picture above loaded")
      messages[messages.count - 1].streaming = false
      await h.show(messages)
      if let it = h.messageItems.last, let b = it.geometry.bottom {
        FollowTheEndTests.partGrows(h, it, from: b, by: 40) { stays("a part below grew") }
      }

      // He scrolls back down to the end: followed again.
      FollowTheEndTests.hisScroll(h, by: FollowTheEndTests.fromEnd(h))
      #expect(h.list.following && h.atEnd, "\(w): back at the end by himself")
      messages[messages.count - 1].streaming = true
      messages[messages.count - 1].text += " " + String(repeating: "Then the last words. ", count: 30)
      await h.show(messages)
      #expect(h.list.following && h.atEnd, "\(w), streaming after he came back: \(FollowTheEndTests.fromEnd(h)) from the end")
    }
  }
}

/// Select mode: the mark beside his message is level with his bubble, at every width (it sat 9 points low: the line
/// under the bubble counted as the message, Looks run 43967703110, 24-select).
@MainActor
@Suite(.serialized) struct SelectMarkTests {
  @Test func theMarkIsLevelWithHisBubble() async throws {
    for width in [567, 900, 1400, 2057] as [CGFloat] {
      let h = ChatListTests.Harness(width: width, height: 700)
      let messages = ChatListTests.messages(12)
      h.config.selected = []
      await h.show(messages, request: ScrollRequest(message: nil, animated: false))
      let mine = h.messageItems.filter { !$0.message.fromBot && $0.geometry.bubble != nil }
      #expect(!mine.isEmpty, "width \(width)")
      for it in mine {
        let mark = try #require(it.geometry.mark, "width \(width)")
        let bubble = try #require(it.geometry.bubble)
        #expect(abs(mark.midY - bubble.midY) <= 0.5, "width \(width): mark at \(mark.midY), bubble at \(bubble.midY)")
      }
    }
  }
}
