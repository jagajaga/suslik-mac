import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
import SuslikUI

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter organiserSnapshots`: the chat organiser's card above All Chats (the
/// preview, then the note with Undo), its review sheet, the Archive's reasons and a suggestion the organiser would
/// file, drawn offscreen (Offscreen.draw), light and dark, at two widths. feature: chats.folders.suggestions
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
      // Archive 2 (the week plan unticked): the note with Undo, and the Archive saying why.
      _ = await store.approveOrganiser(exclude: [105])
      for width in [280, 400] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(sidebar(.all), size: NSSize(width: width, height: 520), look: look, settle: 1),
                            "\(dir)/organiser-note-\(Int(width))-\(name).png")
        try Offscreen.write(await Offscreen.draw(sidebar(.archive), size: NSSize(width: width, height: 420), look: look, settle: 1),
                            "\(dir)/organiser-archive-\(Int(width))-\(name).png")
      }
    }
  }
}
