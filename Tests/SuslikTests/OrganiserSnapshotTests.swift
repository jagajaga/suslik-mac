import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
import SuslikUI

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter organiserSnapshots`: the chat organiser's card above All Chats (the
/// preview, then the note with Undo), its review sheet, the Archive's reasons and a suggestion the organiser would
/// file, Archive's chats gone at once and a job stopped on a failure (two chats back, why), drawn offscreen (Offscreen.draw), light and dark, at two widths. feature: chats.folders.suggestions
@MainActor @Suite struct OrganiserSnapshotTests {
  @Test func organiserSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                        backend: DemoBackend(wordDelay: 0, organiser: true), outbox: Outbox(url: nil))
      await store.refresh()
      func sidebar(_ place: Place) -> some View {
        SidebarView(store: store, selection: .constant(nil), chosen: .constant([]), place: .constant(place),
                    finder: SearchPaletteModel(backend: store.backend, presentation: .list))
      }
      for width in [280, 400] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(sidebar(.all), size: NSSize(width: width, height: 520), look: look, settle: 1),
                            "\(dir)/organiser-card-\(Int(width))-\(name).png")
      }
      try Offscreen.write(await Offscreen.draw(OrganiserReview(store: store, close: {}), size: NSSize(width: 500, height: 420), look: look, settle: 1),
                          "\(dir)/organiser-sheet-\(name).png")
      let rows = VStack(alignment: .leading, spacing: 0) {
        ForEach(store.reviewItems.filter { $0.suggestion.wouldFile }) { item in SuggestionListRow(store: store, item: item).padding(.horizontal, 12) }
        Spacer()
      }
      try Offscreen.write(await Offscreen.draw(rows, size: NSSize(width: 300, height: 140), look: look), "\(dir)/organiser-wouldfile-\(name).png")
      // Archive 2 (the week plan unticked), the demo's archiving held: "Archiving 2 chats…" in the card's place.
      let demo = try #require(store.backend as? DemoBackend)
      await demo.holdOrganiser(true)
      await store.approveOrganiser(exclude: [105])?.value
      for width in [280, 400] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(sidebar(.all), size: NSSize(width: width, height: 520), look: look, settle: 1),
                            "\(dir)/organiser-archiving-\(Int(width))-\(name).png")
      }
      try await window(store, look: look, "\(dir)/window-archiving", name)
      // Let go: both archived, then the note with Undo, and the Archive saying why.
      await demo.holdOrganiser(false)
      for _ in 0..<300 where store.organiser.archiving != nil {
        try await Task.sleep(for: .milliseconds(10))
        await store.refresh()
      }
      try await window(store, look: look, "\(dir)/window-note", name)
      for width in [280, 400] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(sidebar(.all), size: NSSize(width: width, height: 520), look: look, settle: 1),
                            "\(dir)/organiser-note-\(Int(width))-\(name).png")
        try Offscreen.write(await Offscreen.draw(sidebar(.archive), size: NSSize(width: width, height: 420), look: look, settle: 1),
                            "\(dir)/organiser-archive-\(Int(width))-\(name).png")
      }
      // The folder part: beside the chats, then alone with its card, and tidied.
      for only in [false, true] {
        let tidying = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                            backend: DemoBackend(wordDelay: 0, organiser: true), outbox: Outbox(url: nil))
        await (tidying.backend as? DemoBackend)?.offerFolders(only: only)
        await tidying.refresh()
        let what = only ? "folders-only" : "folders"
        try Offscreen.write(await Offscreen.draw(OrganiserReview(store: tidying, close: {}), size: NSSize(width: 500, height: 540), look: look, settle: 1),
                            "\(dir)/organiser-\(what)-sheet-\(name).png")
        guard only else { continue }
        for done in [false, true] {
          if done { await tidying.approveOrganiser(exclude: [], folders: true)?.value }
          for width in [280, 400] as [CGFloat] {
            let side = SidebarView(store: tidying, selection: .constant(nil), chosen: .constant([]), place: .constant(.all),
                                   finder: SearchPaletteModel(backend: tidying.backend, presentation: .list))
            try Offscreen.write(await Offscreen.draw(side, size: NSSize(width: width, height: 520), look: look, settle: 1),
                                "\(dir)/organiser-folders-\(done ? "done" : "card")-\(Int(width))-\(name).png")
          }
        }
      }
      // feature: chats.folders.suggestions
      // A job that stops after its first chat: the other two back in All Chats, why, Try again.
      let failing = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                          backend: DemoBackend(wordDelay: 0, organiser: true), outbox: Outbox(url: nil))
      await failing.refresh()
      await (failing.backend as? DemoBackend)?.failOrganiser(true)
      await failing.approveOrganiser(exclude: [])?.value
      for _ in 0..<300 where failing.lastError == nil {
        try await Task.sleep(for: .milliseconds(10))
        await failing.refresh()
      }
      for width in [280, 400] as [CGFloat] {
        let side = SidebarView(store: failing, selection: .constant(nil), chosen: .constant([]), place: .constant(.all),
                               finder: SearchPaletteModel(backend: failing.backend, presentation: .list))
        try Offscreen.write(await Offscreen.draw(side, size: NSSize(width: width, height: 520), look: look, settle: 1),
                            "\(dir)/organiser-failed-\(Int(width))-\(name).png")
      }
      try await window(failing, look: look, "\(dir)/window-failed", name)
    }
  }

  /// The whole window at 1180 and 1600 wide (the sidebar's glass and the toolbar do not draw offscreen).
  func window(_ store: Store, look: NSAppearance.Name, _ path: String, _ name: String) async throws {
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
      w.close()
    }
  }
}
