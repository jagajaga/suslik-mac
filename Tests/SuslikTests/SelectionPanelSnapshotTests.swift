import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter selectionPanelSnapshots`: the "N Chats Selected" and "N Notifications
/// Selected" panels drawn in an offscreen window (AppKit's own drawing of the controls: no glass), light and dark, at
/// the widths the detail column has in a narrow, a default and a wide window, to look at without a screen session.
/// feature: chats.multiselect, inbox.multiselect
@MainActor @Suite struct SelectionPanelSnapshotTests {
  @Test func selectionPanelSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    _ = NSApplication.shared
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    let sections = Sections(store: store)
    await sections.loadInbox()
    let chats = ChatSelection(Array(store.chats.dropFirst(2).prefix(3)))
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [400, 672, 1220] as [CGFloat] {
        try write(ChatsSelectedView(store: store, selection: chats), width: width, look: look, to: "\(dir)/chats-selected-\(Int(width))-\(name).png")
        try write(InboxSelection(sections: sections, ids: Set(sections.inbox.prefix(3).map(\.id))).environment(sections), width: width, look: look,
                  to: "\(dir)/inbox-selected-\(Int(width))-\(name).png")
      }
    }
  }

  private func write(_ view: some View, width: CGFloat, look: NSAppearance.Name, to path: String) throws {
    let size = NSSize(width: width, height: 520)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: look)
    let host = NSHostingView(rootView: view.frame(width: width, height: 520).background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, look == .darkAqua ? .dark : .light))
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
}
