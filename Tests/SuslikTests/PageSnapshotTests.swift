import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// Pages drawn in an offscreen window (AppKit's own drawing: text views and controls as on screen, no glass), to look
/// at without a screen session and to check that what a page says is drawn at all.
@MainActor enum Offscreen {
  /// [view] in a borderless window of [size], given [settle] seconds for its tasks, as a bitmap.
  static func draw(_ view: some View, size: NSSize, look: NSAppearance.Name = .aqua, settle: Double = 0.6) async -> NSBitmapImageRep? {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: look)
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, look == .darkAqua ? .dark : .light))
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
  }

  /// [view] in the live panel's own window, on screen and drawn by the window server (glass included), as a bitmap:
  /// `cacheDisplay` (draw above) renders glass without its vibrancy, and in dark the panel's text came out black on
  /// the dark card. Needs a screen session (scripts/screen-session.sh); nil without one.
  static func onScreen(_ view: some View, size: NSSize, look: NSAppearance.Name, settle: Double = 1.0) async -> NSBitmapImageRep? {
    _ = NSApplication.shared
    let before = NSApp.appearance
    NSApp.appearance = NSAppearance(named: look)
    defer { NSApp.appearance = before }
    let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
    let origin = CGPoint(x: screen.minX + 60, y: screen.maxY - 60 - size.height)
    // What is behind the panel on screen: the window's own background, as in the offscreen pictures.
    let back = NSWindow(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    back.appearance = NSAppearance(named: look)
    back.backgroundColor = .windowBackgroundColor
    back.isOpaque = true
    back.orderFrontRegardless()
    let panel = LivePanelWindow.make(size: size)
    panel.sharingType = .readOnly   // the app's panel is left out of every picture; this one is for the record
    panel.appearance = NSAppearance(named: look)
    let host = NSHostingView(rootView: view.preferredColorScheme(look == .darkAqua ? .dark : .light))
    host.sizingOptions = []
    panel.contentView = host
    panel.setFrame(NSRect(origin: origin, size: size), display: true)
    panel.orderFrontRegardless()
    try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
    defer { panel.orderOut(nil); back.orderOut(nil) }
    guard let picture = WindowPicture.of([panel.windowNumber, back.windowNumber]) else { return nil }
    let rep = NSBitmapImageRep(cgImage: picture)
    rep.size = size   // points, as draw's
    return rep
  }

  static func write(_ rep: NSBitmapImageRep?, _ path: String) throws {
    try rep?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }

  /// The share of [rect]'s pixels (in points, from the top left) that differ from the pixel at its top left corner:
  /// 0 for an empty area, a few percent and up where text is drawn.
  static func ink(_ rep: NSBitmapImageRep, in rect: CGRect) -> Double {
    let k = CGFloat(rep.pixelsWide) / rep.size.width
    let x0 = Int(rect.minX * k), y0 = Int(rect.minY * k), x1 = min(rep.pixelsWide, Int(rect.maxX * k)), y1 = min(rep.pixelsHigh, Int(rect.maxY * k))
    guard x1 > x0, y1 > y0, let base = rep.colorAt(x: x0, y: y0) else { return 0 }
    var marked = 0
    for y in y0..<y1 { for x in x0..<x1 {
      guard let c = rep.colorAt(x: x, y: y) else { continue }
      if abs(c.redComponent - base.redComponent) + abs(c.greenComponent - base.greenComponent) + abs(c.blueComponent - base.blueComponent) > 0.25 { marked += 1 }
    } }
    return Double(marked) / Double((x1 - x0) * (y1 - y0))
  }
}

@MainActor @Suite struct PageSnapshotTests {
  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter pageSnapshots`
  @Test func pageSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    let sections = Sections(store: store)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [400, 672, 1220] as [CGFloat] {
        let note = NotePage(sections: sections, path: "Projects/Notes on item 1.md").environment(sections)
        try Offscreen.write(await Offscreen.draw(note, size: NSSize(width: width, height: 640), look: look), "\(dir)/note-\(Int(width))-\(name).png")
      }
      sections.notePath = "Projects/Notes on item 1.md"
      try Offscreen.write(await Offscreen.draw(NotesList(sections: sections).environment(sections), size: NSSize(width: 300, height: 640), look: look, settle: 1.5),
                          "\(dir)/notes-list-\(name).png")
      await sections.loadInbox()
      if let first = sections.inbox.first {
        sections.inboxSelection = first.id
        for width in [400, 672] as [CGFloat] {
          try Offscreen.write(await Offscreen.draw(SectionDetail(place: .inbox, sections: sections).environment(sections), size: NSSize(width: width, height: 420), look: look),
                              "\(dir)/inbox-\(Int(width))-\(name).png")
        }
      }
      await sections.loadMeetings()
      for width in [400, 672, 1220] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(PersonPage(sections: sections, id: "v_marcus").environment(sections), size: NSSize(width: width, height: 360), look: look, settle: 1),
                            "\(dir)/person-\(Int(width))-\(name).png")
        try Offscreen.write(await Offscreen.draw(RecordingPage(sections: sections, id: "rec_kickoff").environment(sections), size: NSSize(width: width, height: 360), look: look, settle: 1),
                            "\(dir)/recording-\(Int(width))-\(name).png")
        sections.recordingTab = .people
        try Offscreen.write(await Offscreen.draw(RecordingPage(sections: sections, id: "rec_kickoff").environment(sections), size: NSSize(width: width, height: 360), look: look, settle: 1),
                            "\(dir)/recording-people-\(Int(width))-\(name).png")
        sections.recordingTab = .summary
      }
      // A suggestion's decision bar, from the widest chat column to the narrowest (one line, then two).
      for item in store.reviewItems.prefix(2) {
        for width in [380, 560, 1220] as [CGFloat] {
          try Offscreen.write(await Offscreen.draw(VStack(spacing: 0) { DecisionBar(store: store, item: item, newFolder: {}); Spacer() },
                                                   size: NSSize(width: width, height: 110), look: look),
                              "\(dir)/decision-\(item.kind)-\(Int(width))-\(name).png")
        }
      }
      // Settings, each tab at its own height.
      let model = AppModel()
      model.open(Session(server: "demo", token: "demo", ownerName: "Alex", botName: "Суслик"), backend: DemoBackend(wordDelay: 0), persistOutbox: false)
      // This Mac shows only with Suslik installed here (LocalLifecycleTests draws it).
      for tab in SettingsTab.allCases where tab != .thisMac {
        SettingsRouter.shared.tab = tab
        let rep = await Offscreen.draw(SettingsView(model: model), size: NSSize(width: 640, height: 640), look: look, settle: 1.2)
        try Offscreen.write(rep, "\(dir)/settings-\(tab.rawValue)-\(name).png")
      }
    }
  }

  /// A note's body is drawn: its paragraphs, headings and lists, not only the code block under them (on macOS 26 the
  /// whole body was blank in the window: Looks run 43949826956, 30-note).
  @Test func aNotesBodyIsDrawn() async throws {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    let sections = Sections(store: store)
    for width in [400, 672, 1220] as [CGFloat] {
      let note = NotePage(sections: sections, path: "Projects/Notes on item 1.md").environment(sections)
      let rep = try #require(await Offscreen.draw(note, size: NSSize(width: width, height: 640)))
      // Under the title and the "Updated" line (24 + ~75 down), above where the code block can start.
      let body = Offscreen.ink(rep, in: CGRect(x: 32, y: 96, width: min(width, 780) - 64, height: 150))
      #expect(body > 0.01, "width \(width): \(body)")
    }
  }

  /// The text of a page is drawn by the text system it is measured with, and all of it is laid out at once.
  @Test func selectableTextDrawsWithTheTextSystemItIsMeasuredWith() {
    let v = SelectableText.makeView()
    #expect(v.textLayoutManager == nil)
    v.textStorage?.setAttributedString(NSAttributedString(string: String(repeating: "A sample note with a line of text. ", count: 20),
                                                          attributes: [.font: NSFont.preferredFont(forTextStyle: .body)]))
    for width in [200, 380, 716] as [CGFloat] {
      v.setFrameSize(NSSize(width: width, height: 10))
      let layout = try! #require(v.layoutManager), container = try! #require(v.textContainer)
      layout.ensureLayout(for: container)
      let drawn = layout.usedRect(for: container).height
      let measured = SelectableText.measure(v.textStorage!, width: width).height
      #expect(layout.numberOfGlyphs > 0)
      #expect(abs(drawn - measured) < 1, "width \(width): drawn \(drawn), measured \(measured)")
    }
  }
}
