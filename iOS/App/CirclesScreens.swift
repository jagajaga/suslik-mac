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
    ScrollView {
      AsksPlace(model: model).padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .navigationTitle(model.asksAnswer?["title"]?.string ?? model.word("title.asks"))
    .navigationBarTitleDisplayMode(.inline)
    .freshness([model.asksFresh])
    .refreshable { await model.loadAsks() }
  }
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
        CirclesPlace(model: model, route: route, contourName: { store.contours.shown?[id: $0]?.name }, open: open, back: back).padding(16)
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
    .task { await store.contours.loadIfNeeded() }
    .refreshable {
      await model.loadLogs()
      await model.loadCircles()
      await model.loadAskers()
      await model.loadSettings()
    }
  }
}
