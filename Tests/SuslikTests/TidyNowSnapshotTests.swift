import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter tidyNowSnapshots`: Tidy Chats Now on the Mac, drawn offscreen, light and
/// dark: the window with the chat list's toolbar menu, the menu itself, the sheet (looking, the chats with one kept,
/// nothing to tidy), "Archived N chats" with Undo at the window's foot, and Settings ▸ Chats ▸ Auto-archive.
/// feature: chats.tidy_now, chats.auto_archive_level
@MainActor @Suite struct TidyNowSnapshotTests {
  @Test func tidyNowSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      let demo = DemoBackend(wordDelay: 0, organiser: true)
      let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: demo, outbox: Outbox(url: nil))
      await store.refresh()
      try await window(store, look: look, "\(dir)/tidy-window", name) { w in
        // The toolbar's menu as AppKit draws it, under the window's picture.
        let menu = TidyNowMenuTests.menu(of: (w.toolbar?.items ?? []).first { $0.label == "Chat List" })
        if let menu { try Self.drawMenu(menu, look: look, "\(dir)/tidy-menu-\(name).png") }
      }
      // The sheet while the server looks.
      await demo.holdOrganiserTidy(true)
      store.tidyChatsNow()
      try Offscreen.write(await Offscreen.draw(OrganiserReview(store: store, tidyNow: true, close: {}), size: NSSize(width: 500, height: 120), look: look, settle: 1),
                          "\(dir)/tidy-sheet-looking-\(name).png")
      await demo.holdOrganiserTidy(false)
      for _ in 0..<300 where store.tidyNow != .review { try await Task.sleep(for: .milliseconds(10)) }
      try Offscreen.write(await Offscreen.draw(OrganiserReview(store: store, tidyNow: true, close: {}), size: NSSize(width: 500, height: 400), look: look, settle: 1),
                          "\(dir)/tidy-sheet-\(name).png")
      // Keep on for the week plan: "Archive 4".
      let kept = KeptPreview(store: store, kept: [105])
      try Offscreen.write(await Offscreen.draw(kept, size: NSSize(width: 500, height: 400), look: look, settle: 1), "\(dir)/tidy-sheet-kept-\(name).png")
      // A long title beside the Reference mark and Keep, at the sheet's width: cut with "…", never under the switch.
      let long = OrganiserItem(chatId: 1, title: "Notes on the long planning thread for the spring workshop and its venue",
                               reason: "Not opened for a week; you come back to it now and then, mostly to look up the venue's address", reference: true)
      try Offscreen.write(await Offscreen.draw(OrganiserKeepRow(item: long, keep: .constant(false)).padding(20), size: NSSize(width: 500, height: 80), look: look),
                          "\(dir)/tidy-row-long-\(name).png")
      // Archive with the week plan kept: the notice at the window's foot, the archiving held so it stays.
      await demo.holdOrganiser(true)
      store.approveOrganiser(exclude: [105])
      store.closeTidyNow()
      try await window(store, look: look, "\(dir)/tidy-undo", name)
      await demo.holdOrganiser(false)
      // Settings ▸ Chats.
      let model = AppModel()
      model.open(Session(server: "demo", token: "demo", ownerName: "Alex", botName: "Суслик"), backend: DemoBackend(wordDelay: 0, organiser: true), persistOutbox: false)
      await model.store?.refresh()
      SettingsRouter.shared.tab = .chats
      try Offscreen.write(await Offscreen.draw(SettingsView(model: model), size: NSSize(width: 640, height: ChatsSettingsPage.height + 60), look: look, settle: 1.2),
                          "\(dir)/settings-chats-\(name).png")
      // Nothing to tidy: Gentle, everything it offers archived.
      await store.setOrganiserLevel("gentle")
      await store.tidyChatsNow()?.value
      await store.approveOrganiser(exclude: [])?.value
      for _ in 0..<300 where store.organiser.archiving != nil { try await Task.sleep(for: .milliseconds(10)); await store.refresh() }
      await store.tidyChatsNow()?.value
      #expect(store.tidyNow == .nothing)
      try Offscreen.write(await Offscreen.draw(OrganiserReview(store: store, tidyNow: true, close: {}), size: NSSize(width: 500, height: 120), look: look, settle: 1),
                          "\(dir)/tidy-sheet-empty-\(name).png")
      store.closeTidyNow()
    }
  }

  /// The sheet with [kept] already on (as after his taps).
  struct KeptPreview: View {
    let store: Store
    let kept: Set<Int64>
    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        let items = store.organiser.preview?.items ?? []
        Text(store.organiser.preview?.title ?? "").font(.headline)
        ForEach(items) { it in OrganiserKeepRow(item: it, keep: .constant(kept.contains(it.chatId))) }
        HStack {
          Spacer()
          Button("Cancel") {}
          Button("Archive \(OrganiserReview.archiving(items, kept: kept))") {}.keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
    }
  }

  /// [menu] drawn as AppKit draws its items (each item's own view is not there for a plain item: its title and its key
  /// equivalent in a menu-like panel).
  static func drawMenu(_ menu: NSMenu, look: NSAppearance.Name, _ path: String) throws {
    let rows = menu.items.filter { !$0.isHidden }
    let width: CGFloat = 240, rowHeight: CGFloat = 24
    let size = NSSize(width: width, height: CGFloat(rows.count) * rowHeight + 12)
    let view = MenuPicture(rows: rows.map { ($0.title, $0.isSeparatorItem, Self.shortcut($0)) }, width: width, rowHeight: rowHeight)
    let host = NSHostingView(rootView: view.environment(\.colorScheme, look == .darkAqua ? .dark : .light))
    host.frame = NSRect(origin: .zero, size: size)
    let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: look)
    w.contentView = host
    host.layoutSubtreeIfNeeded()
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)
    if let rep { host.cacheDisplay(in: host.bounds, to: rep) }
    try Offscreen.write(rep, path)
  }

  static func shortcut(_ item: NSMenuItem) -> String {
    guard !item.keyEquivalent.isEmpty else { return "" }
    let m = item.keyEquivalentModifierMask
    return (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
      + item.keyEquivalent.uppercased()
  }

  struct MenuPicture: View {
    let rows: [(String, Bool, String)]
    let width: CGFloat
    let rowHeight: CGFloat
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(rows.indices, id: \.self) { i in
          if rows[i].1 { Divider().padding(.vertical, 4) } else {
            HStack {
              Text(rows[i].0)
              Spacer()
              Text(rows[i].2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).frame(height: rowHeight)
          }
        }
      }
      .padding(.vertical, 6)
      .frame(width: width)
      .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
    }
  }

  /// The whole window, toolbar included, at 1180 and 1600 wide.
  func window(_ store: Store, look: NSAppearance.Name, _ path: String, _ name: String, also: ((NSWindow) throws -> Void)? = nil) async throws {
    for size in [NSSize(width: 1180, height: 780), NSSize(width: 1600, height: 900)] {
      let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                       backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      w.appearance = NSAppearance(named: look)
      w.contentView = NSHostingView(rootView: RootView(store: store, signOut: {}).environment(\.colorScheme, look == .darkAqua ? .dark : .light))
      w.setContentSize(size)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      let frame = try #require(w.contentView?.superview)
      frame.layoutSubtreeIfNeeded()
      let rep = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
      frame.cacheDisplay(in: frame.bounds, to: rep)
      try Offscreen.write(rep, "\(path)-\(Int(size.width))-\(name).png")
      if size.width == 1180 { try also?(w) }
      w.close()
    }
  }
}
