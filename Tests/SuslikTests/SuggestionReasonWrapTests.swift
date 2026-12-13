import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// A suggestion's reason is readable in full (the owner: nothing cut off): in a narrow list column it wraps onto more
/// lines and the row grows, rather than ending in "…". Measured with AppKit's own layout (NSHostingView.fittingSize).
/// feature: chats.folders.suggestions
@MainActor @Suite struct SuggestionReasonWrapTests {
  func height(_ store: Store, _ item: SuggestionItem, width: CGFloat) -> CGFloat {
    _ = NSApplication.shared
    let host = NSHostingView(rootView: SuggestionListRow(store: store, item: item).frame(width: width))
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
  }

  @Test func aLongReasonWrapsInsteadOfBeingCut() async throws {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                      backend: DemoBackend(wordDelay: 0, tidy: true), outbox: Outbox(url: nil))
    await store.refresh()
    var item = try #require(store.reviewItems.first { $0.kind == .add })
    item.suggestion.wouldFile = false
    item.suggestion.why = "A trip"
    let one = height(store, item, width: 240)
    // Longer than the server's longest (~45 characters): more than one line at 240 pt.
    item.suggestion.why = "The Golvik trip, like your other Golvik chats and the hotel"
    let long = height(store, item, width: 240)
    let line = NSLayoutManager().defaultLineHeight(for: NSFont.preferredFont(forTextStyle: .caption1))
    #expect(long - one >= 0.8 * line, "a long reason takes more lines (\(one) → \(long) pt, a line is \(line) pt), not one line cut with …")
    // Wide enough for one line: the row is as short as with a short reason.
    #expect(abs(height(store, item, width: 900) - one) < 1)
  }
}
