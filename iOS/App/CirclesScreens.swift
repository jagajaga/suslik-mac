import SwiftUI
import SuslikKit
import SuslikUI

// iOS only: the Mac shows Asks as a section beside Inbox and Circles in its detail column and in Settings (AsksView.swift);
// the phone pushes each screen from the menu and from Settings.
// feature: asks.list, asks.decide, asks.dismiss, asks.digest, asks.undo, asks.release_hold
/// Asks on the phone: the shared AsksPlace, scrolling under its title, with its freshness indicator.
struct AsksScreen: View {
  let store: Store

  var body: some View {
    let model = store.circles
    ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          AsksPlace(model: model).padding(16)
          Color.clear.frame(height: 1).id(Self.end)
        }
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .navigationTitle(model.asksTitle ?? PhonePlace.asks.title)
      .navigationBarTitleDisplayMode(.inline)
      .freshness([model.asksFresh])
      .refreshable { await model.loadAsks() }
      // The captures' "-scroll end": the page's end (a declined card, today's automatic answers), once the questions are
      // in; "-scroll auto": the first card's "Goes automatically" line, in the middle of the screen.
      .task {
        let auto = PhoneLaunch.current.scrollTo == "auto"
        guard PhoneLaunch.current.scrollEnd || auto else { return }
        for _ in 0..<50 where model.asksAnswer == nil { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(300))
        if auto, let c = model.openCards.first(where: { model.autoLine($0) != nil }) {
          proxy.scrollTo(AsksPlace.autoLine(c.ask), anchor: .center)
        } else if !auto {
          proxy.scrollTo(Self.end, anchor: .bottom)
        }
      }
    }
  }

  private static let end = "asks-end"
}

// iOS only: the Mac shows these screens in its Asks section and its Settings window (AsksView.swift); the phone pushes each.
// feature: circles.edit, circles.preview, circles.settings, circles.calendars, circles.trips, askers.list, askers.invite
// feature: askers.confirm, askers.revoke, askers.reinvite, people.asks_history, approvers.manage, approvers.recovery
/// A screen of Settings ▸ Circles on the phone: the shared CirclesPlace (home, a circle's editor, a person's page).
struct CirclesScreen: View {
  let store: Store
  let route: CirclesRoute
  var open: (CirclesRoute) -> Void = { _ in }
  var back: () -> Void = {}

  var body: some View {
    let model = store.circles
    ScrollViewReader { proxy in
      ScrollView {
        CirclesPlace(model: model, route: route, open: open, back: back).padding(16)
      }
      // the captures' invite step: its card once the link is made
      .onChange(of: model.invites.count) { _, _ in
        if CirclesCapture.inviteFirst { withAnimation { proxy.scrollTo(CirclesCapture.inviteCard, anchor: .center) } }
      }
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .navigationTitle(CirclesPlace.title(route, model))
    .navigationBarTitleDisplayMode(.inline)
    // the contours' own names, for a circle's "Where answers may come from"
    .refreshable {
      await model.loadLogs()
      await model.loadCircles()
      await model.loadAskers()
      await model.loadSettings()
    }
  }
}
