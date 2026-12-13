import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter suggestionSelectionSnapshots`: the "N Suggestions Selected" panel, the
/// list's rows and the drag preview drawn offscreen (ImageRenderer: no window server, so menus and glass are not as on
/// screen) over the demo's suggestions, light and dark, at two widths, to look at without a screen session.
/// feature: chats.folders.suggestions.multiselect
@MainActor @Suite struct SuggestionSelectionSnapshotTests {
  @Test func suggestionSelectionSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    store.pick(Set(store.reviewItems.map(\.id)))
    let all = SuggestionBatch(store.reviewPicked)
    let chats = SuggestionBatch(store.reviewItems.filter { $0.kind == .add })
    for (scheme, look) in [(ColorScheme.light, "light"), (.dark, "dark")] {
      let back = scheme == .dark ? Color(white: 0.16) : Color(white: 0.96)
      for width in [520, 860] {
        for (batch, name) in [(all, "mixed"), (chats, "chats")] {
          let view = SuggestionsSelectedView(store: store, batch: batch)
            .frame(width: CGFloat(width), height: 560).background(back).environment(\.colorScheme, scheme)
          try write(view, "\(dir)/suggestions-\(name)-\(width)-\(look).png")
        }
      }
      let rows = VStack(alignment: .leading, spacing: 0) {
        ForEach(store.reviewItems) { item in SuggestionListRow(store: store, item: item).padding(.horizontal, 12) }
        Divider().padding(.vertical, 8)
        SuggestionDragPreview(store: store, item: store.reviewItems[1]).padding(12)
      }
      .frame(width: 300, alignment: .topLeading).background(back).environment(\.colorScheme, scheme)
      try write(rows, "\(dir)/suggestions-rows-\(look).png")
    }
  }

  private func write(_ view: some View, _ path: String) throws {
    let r = ImageRenderer(content: view)
    r.scale = 2
    guard let image = r.cgImage else { return }
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
}
