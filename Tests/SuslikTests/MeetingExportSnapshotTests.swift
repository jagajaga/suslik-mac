import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter meetingExportSnapshots`: the save / share sheet (choosing, loading, some
/// left out) and the "N Meetings Selected" panel with Save and Share, drawn offscreen in light and dark to look at
/// without a screen session. feature: meetings.export
@MainActor @Suite struct MeetingExportSnapshotTests {
  @Test func meetingExportSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    _ = NSApplication.shared
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    let sections = Sections(store: store)
    await sections.loadMeetings()
    let ids = Array(sections.recordings.filter(\.done).prefix(3).map(\.id))
    #expect(ids.count == 3)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      try write(MeetingExportSheet(sections: sections, request: .init(ids: ids, action: .share)), look: look, to: "\(dir)/export-share-3-\(name).png")
      try write(MeetingExportSheet(sections: sections, request: .init(ids: [ids[0]], action: .save)), look: look, to: "\(dir)/export-save-1-\(name).png")
      // One meeting's summary as text (feature: meetings.share_summary).
      try write(MeetingExportSheet(sections: sections, request: .init(ids: [ids[0]], action: .share, text: true)), look: look,
                to: "\(dir)/export-share-text-\(name).png")
      try write(MeetingExportSheet(sections: sections, request: .init(ids: ids, action: .share), loaded: 1), look: look, to: "\(dir)/export-loading-\(name).png")
      try write(MeetingExportSheet(sections: sections, request: .init(ids: ids, action: .save), leftOut: ["Kick-off meeting", "Coffee with Jan Novak"]),
                look: look, to: "\(dir)/export-leftout-\(name).png")
      for width in [400, 672, 1220] as [CGFloat] {
        try write(MeetingsSelection(sections: sections, ids: Set(ids)).frame(width: width, height: 520), look: look, to: "\(dir)/meetings-selected-\(Int(width))-\(name).png")
      }
    }
  }

  /// At the view's own size (a sheet is as big as its content), on the window's background.
  private func write(_ view: some View, look: NSAppearance.Name, to path: String) throws {
    let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, look == .darkAqua ? .dark : .light))
    let size = host.fittingSize
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: look)
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
}
