import AppKit
import Foundation
import Testing
import TGUIKit
import SuslikKit
@testable import Suslik

/// Background work in the chat (feature: chat.background_work): a running task's card sits at the end in the message
/// column, under the last message, at every window width; a finished task's line is drawn at the bot's side, under
/// the message it finished after, even when that message is the owner's.
@MainActor
@Suite(.serialized) struct BackgroundWorkLayoutTests {
  static let widths: [CGFloat] = [567, 900, 1400, 2057]

  static func running(_ id: String, _ title: String) -> BackgroundWork {
    BackgroundWork(id: id, chatId: ChatListTests.chat.id, title: title, startedAt: Date().timeIntervalSince1970 * 1000 - 372_000,
                   modelLabel: "Fable 5.2", thinking: "high",
                   step: BackgroundStep(id: "s1", kind: "note", label: "Reading “2026-04-09 Vexley”"), stepCount: 14,
                   steps: [BackgroundStep(id: "s1", kind: "note", label: "Reading “2026-04-09 Vexley”")])
  }

  /// The end row's cards at [width]: where the card sits, and the end row.
  func cards(_ h: ChatListTests.Harness, width: CGFloat) throws -> (frame: NSRect, row: BottomRowView) {
    h.window.setContentSize(NSSize(width: width, height: 700))
    h.list.container.frame = NSRect(x: 0, y: 0, width: width, height: 700)
    h.list.container.layoutSubtreeIfNeeded()
    h.window.displayIfNeeded()
    let row = try #require(h.list.table.viewNecessary(at: h.list.table.count - 1) as? BottomRowView)
    return (try #require(row.cardFrameForTesting), row)
  }

  @Test func runningCardsSitInTheColumnUnderTheLastMessage() async throws {
    let h = ChatListTests.Harness(width: 567, height: 700)
    h.config.background = [Self.running("a", "Vexley meeting notes")]
    await h.show(ChatListTests.messages(3))
    var one: [CGFloat: CGFloat] = [:]
    for width in Self.widths {
      let (f, row) = try cards(h, width: width)
      let m = ListMetrics(rowWidth: row.bounds.width, selecting: false)
      #expect(f.minX == m.contentX && f.width == m.contentWidth, "width \(width)")
      #expect(f.height > 40, "a title and its step: two lines (width \(width), \(f.height))")
      #expect(row.frame.height >= f.maxY, "the row holds the card (width \(width))")
      one[width] = f.height
    }
    // Two tasks and a turn: three cards, one under the other, in the same place.
    h.config.background.append(Self.running("b", "Read April meetings"))
    h.config.thinking = Activity(chatId: ChatListTests.chat.id, runId: "r", phase: "working", active: true, startedAt: 0, steps: [])
    await h.show(ChatListTests.messages(3))
    for width in Self.widths {
      let (f, row) = try cards(h, width: width)
      let m = ListMetrics(rowWidth: row.bounds.width, selecting: false)
      #expect(f.minX == m.contentX, "width \(width)")
      #expect(f.height > 2 * (one[width] ?? 0), "width \(width): \(f.height) vs one card \(one[width] ?? 0)")
    }
    // Finished: the cards go, the end is padding again.
    h.config.background = []
    h.config.thinking = nil
    await h.show(ChatListTests.messages(3))
    h.list.container.layoutSubtreeIfNeeded()
    let row = try #require(h.list.table.viewNecessary(at: h.list.table.count - 1) as? BottomRowView)
    #expect(row.cardFrameForTesting == nil)
  }

  @Test func aFinishedTaskLineIsAtTheBotsSideUnderTheOwnersMessage() async throws {
    let h = ChatListTests.Harness(width: 900, height: 700)
    var messages = ChatListTests.messages(4)
    // The last one is the owner's: the task finished after it.
    let last = messages.count - 1
    messages[last] = Message(id: messages[last].id, chatId: ChatListTests.chat.id, role: "user", text: "Collect the material, please", date: messages[last].date)
    let ended = (messages[last].date + 60) * 1000
    let done = BackgroundWork(id: "d", chatId: ChatListTests.chat.id, title: "Vexley meeting notes", status: "done",
                              startedAt: ended - 18 * 60_000, endedAt: ended, modelLabel: "Fable 5.2", thinking: "high")
    h.config.entries = Timeline.attach([done], to: Timeline.entries(messages, firstUnread: nil))
    h.config.lastReply = messages.last(where: { $0.fromBot })?.id
    h.config.scrollRequest = ScrollRequest(message: nil, animated: false)
    h.list.update(h.config, actions: ChatListActions(), environment: ChatEnvironment())
    await h.settle(count: messages.count)
    for width in Self.widths {
      h.window.setContentSize(NSSize(width: width, height: 700))
      h.list.container.frame = NSRect(x: 0, y: 0, width: width, height: 700)
      h.list.container.layoutSubtreeIfNeeded()
      h.window.displayIfNeeded()
      // The line is a SwiftUI part: it draws once the run loop has turned after its row got the new width. A busy
      // Mac (the other runner's build) gave it no turn before the first look: "the line is drawn" was red at 567. So
      // the run loop turns until it is drawn, at most 10 s; a line never drawn still fails below.
      let end = Date().addingTimeInterval(10)
      while Date() < end, Self.bottomInk(h) == nil {
        try await Task.sleep(for: .milliseconds(20))
        h.list.container.layoutSubtreeIfNeeded()
        h.window.displayIfNeeded()
      }
      let it = try #require(h.messageItems.last)
      #expect(it.model.parts(.bottom).contains(.background(done)))
      let bottom = try #require(it.geometry.bottom, "width \(width)")
      let bubble = try #require(it.geometry.bubble, "width \(width)")
      let m = ListMetrics(rowWidth: h.list.table.frame.width, selecting: false)
      #expect(bottom.minY >= bubble.maxY, "under the owner's bubble (width \(width))")
      // Where its words are drawn: the ink of the bottom part, measured in a rendered picture.
      let row = try #require(h.list.table.viewNecessary(at: it.index) as? MessageRowView)
      let content = try #require(row.subviews.first)
      let inContainer = content.convert(bottom, to: h.list.container)
      let ink = try #require(Self.ink(in: inContainer, of: h), "the line is drawn (width \(width))")
      #expect(ink.minX < m.zoneX + 8, "starts at the bot's side, \(ink.minX) vs zone \(m.zoneX) (width \(width))")
      #expect(ink.maxX < m.zoneX + m.zoneWidth - 40, "not right-aligned like the owner's bubble (width \(width))")
      #expect(ink.maxX <= inContainer.maxX + 0.5, "not clipped on the right (width \(width))")
    }
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter BackgroundWorkLayoutTests`: a chat with a finished, a failed and two
  /// running tasks, offscreen (no window server, so no glass), light and dark at two widths.
  @Test func snapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var messages = ChatListTests.messages(6)
    let last = messages.count - 1
    messages[last] = Message(id: messages[last].id, chatId: ChatListTests.chat.id, role: "user", text: "Collect the material from my meetings with Vexley", date: messages[last].date)
    let t = messages[last].date * 1000
    var failed = BackgroundWork(id: "f", chatId: ChatListTests.chat.id, title: "Vexley meeting notes", status: "failed", startedAt: t + 1_000,
                                endedAt: t + 4_000, modelLabel: "Fable 5.2", thinking: "medium")
    failed.error = "LLM request rejected: this model needs a newer Claude Code"
    let done = BackgroundWork(id: "d", chatId: ChatListTests.chat.id, title: "October notes check", status: "done", startedAt: t + 2_000,
                              endedAt: t + 1_082_000, modelLabel: "Opus 5.5", thinking: "medium")
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [CGFloat(380), 760, 1400] {
        let h = ChatListTests.Harness(width: width, height: 760)
        h.window.appearance = NSAppearance(named: look)
        h.config.background = [Self.running("a", "Vexley meeting notes"), Self.running("b", "A very long title for a task the bot was asked to do about the quarterly numbers")]
        h.config.entries = Timeline.attach([failed, done], to: Timeline.entries(messages, firstUnread: nil))
        h.config.lastReply = messages.last(where: { $0.fromBot })?.id
        h.config.scrollRequest = ScrollRequest(message: nil, animated: false)
        h.list.update(h.config, actions: ChatListActions(), environment: ChatEnvironment())
        await h.settle(count: messages.count)
        try? await Task.sleep(nanoseconds: 500_000_000)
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
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/background-\(name)-\(Int(width)).png"))
      }
    }
  }

  /// The ink of the last message's bottom part (nil: nothing drawn there yet).
  static func bottomInk(_ h: ChatListTests.Harness) -> NSRect? {
    guard let it = h.messageItems.last, let bottom = it.geometry.bottom,
          let row = h.list.table.viewNecessary(at: it.index) as? MessageRowView, let content = row.subviews.first else { return nil }
    return ink(in: content.convert(bottom, to: h.list.container), of: h)
  }

  /// The box around what is drawn inside [rect] (container coordinates), nil when nothing is.
  static func ink(in rect: NSRect, of h: ChatListTests.Harness) -> NSRect? {
    let view = h.list.container
    let scale: CGFloat = 2
    let size = view.bounds.size
    guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.scaleBy(x: scale, y: scale)
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(origin: .zero, size: size))
    view.layer?.render(in: ctx)
    guard let data = ctx.data else { return nil }
    let bpr = ctx.bytesPerRow
    let px = data.bindMemory(to: UInt8.self, capacity: bpr * ctx.height)
    // The container is not flipped: its y counts from the bottom, the bitmap's rows from the top.
    let flipped = view.isFlipped
    var box: NSRect?
    let x0 = max(0, Int(rect.minX * scale)), x1 = min(ctx.width - 1, Int(rect.maxX * scale))
    let yTop = flipped ? rect.minY : size.height - rect.maxY
    let y0 = max(0, Int(yTop * scale)), y1 = min(ctx.height - 1, Int((yTop + rect.height) * scale))
    guard x0 < x1, y0 < y1 else { return nil }
    for y in y0...y1 {
      for x in x0...x1 {
        let p = y * bpr + x * 4
        let lum = (Int(px[p]) + Int(px[p + 1]) + Int(px[p + 2])) / 3
        if lum < 200 {
          let r = NSRect(x: CGFloat(x) / scale, y: 0, width: 1 / scale, height: 1)
          box = box.map { $0.union(r) } ?? r
        }
      }
    }
    return box
  }
}
