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
      // feature: asks.outgoing
      if store.peers.available == true {
        NavigationLink(value: AskedByMeRoute.list) {
          MemoryRow(symbol: "arrow.up.right.circle", tint: MemoryRow.blue, title: String(localized: "Asked by Me"),
                    detail: String(localized: "Your questions to other people's Susliks"), opens: true, probe: "asks asked by me")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 16)
      }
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
          .environment(store.peers)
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

// iOS only: the Mac shows Connected Susliks beside Circles, in its Asks section and its Settings window (AsksView.swift);
// the phone pushes each screen from Settings, as it does Circles.
// feature: peers.pair, peers.verify, peers.ask, peers.remove, peers.rejoin, peers.revoke
/// A screen of Settings ▸ Connected Susliks on the phone: the shared PeersPlace (the list, or one Suslik's page).
struct PeersScreen: View {
  let store: Store
  let route: PeersRoute
  var open: (PeersRoute) -> Void = { _ in }
  var back: () -> Void = {}

  var body: some View {
    let model = store.peers
    ScrollView {
      PeersPlace(model: model, route: route, open: open, back: back).padding(16)
    }
    // the captures' "<screen>-end": scrolled to its end
    .defaultScrollAnchor(PhoneLaunch.current.scrollEnd ? .bottom : nil)
    .task { await Self.showEveryCard(store, route) }
    .background(Color(uiColor: .systemGroupedBackground))
    .navigationTitle(PeersPlace.title(route, model))
    .navigationBarTitleDisplayMode(.inline)
    .freshness([model.peersFresh])
    .refreshable { await model.load() }
  }
}

extension PeersScreen {
  @MainActor private static var shownEveryCard = false

  /// The captures' "peers-cards" (feature: peers.rejoin): every card that asks him to act, and the revocation kept,
  /// its line at the list's end. Once, on the list.
  @MainActor static func showEveryCard(_ store: Store, _ route: PeersRoute) async {
    guard PhoneLaunch.current.screen == "peers-cards", route == .home, !shownEveryCard,
          let demo = store.backend as? DemoBackend else { return }
    shownEveryCard = true
    await demo.demoRejoinCards()
    // keeping it is signed by this device as an approver, which the chains say: those first (run 10's SE kept nothing
    // and said "This device can't approve" when the list came before them)
    if store.circles.state == nil { await store.circles.loadState() }
    if !store.circles.canApprove { await store.circles.loadLogs() }
    let model = store.peers
    if model.available == nil { await model.probe() }
    if !model.revocationKept { await model.keepRevocation() }
    await model.load()
  }
}

/// Asks ▸ Asked by Me, pushed from Asks.
enum AskedByMeRoute: Hashable { case list }

// iOS only: the Mac shows it in its Asks section (AsksView.swift).
// feature: asks.outgoing
/// Asks ▸ Asked by Me on the phone: the shared AskedByMePlace, with its freshness indicator.
struct AskedByMeScreen: View {
  let store: Store

  var body: some View {
    let model = store.peers
    ScrollView {
      AskedByMePlace(model: model).padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .navigationTitle(String(localized: "Asked by Me"))
    .navigationBarTitleDisplayMode(.inline)
    .freshness([model.askedFresh])
    .refreshable { await model.loadAsked() }
  }
}
