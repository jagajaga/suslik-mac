import SwiftUI
import SuslikKit
import SuslikUI

// feature: asks.list, circles.edit
/// The Asks section's list (beside Inbox, spec §15.1): Asks with the number of cards ready to send, and Circles (the
/// shared Settings ▸ Circles screens, also in Settings ▸ Circles). Shown only where the server has circles.
struct AsksList: View {
  @Bindable var sections: Sections
  private var model: CirclesModel { sections.store.circles }

  var body: some View {
    List(selection: Binding<String?>(get: {
      switch sections.asksPart { case .asks: "asks"; case .circles: "circles"; case .askedByMe: "asked"; case .peers: "peers" }
    }, set: { p in
      if p == "asks" { sections.asksPart = .asks } else if p == "circles" { sections.circlesBack = []; sections.asksPart = .circles(.home) }
      else if p == "asked" { sections.asksPart = .askedByMe }
      else if p == "peers" { sections.peersBack = []; sections.asksPart = .peers(.home) }
    })) {
      Section {
        SectionListRow(title: model.asksAnswer?["title"]?.string ?? model.word("title.asks"), summary: model.asksRowLine,
                       icon: "questionmark.bubble", count: model.waitingCards.count, probe: "asks list asks")
          .tag("asks")
        SectionListRow(title: model.circlesAnswer?["title"]?.string ?? model.word("title.circles"), summary: model.circlesAnswer?["text"]?.string ?? "",
                       icon: "circle.circle", probe: "asks list circles")
          .tag("circles")
        // Connected Susliks beside Circles, as in Settings. feature: peers.pair, asks.outgoing
        if sections.store.peers.available == true {
          SectionListRow(title: String(localized: "Connected Susliks"), summary: peersSummary, icon: "point.3.connected.trianglepath.dotted",
                         count: sections.store.peers.waitingForYou, probe: "asks list peers")
            .tag("peers")
          SectionListRow(title: String(localized: "Asked by Me"), summary: askedSummary, icon: "arrow.up.right.circle", probe: "asks list asked")
            .tag("asked")
        }
      }
    }
    .listStyle(.sidebar)
    // every row's title and line from the start, whichever part is open, none waiting for another
    .task {
      async let circles: Void = model.loadCircles()
      // Connected Susliks' and Asked by Me's lines too, before either is opened
      async let peers: Void = loadPeers()
      await model.loadAsksPlace()
      await circles
      await peers
    }
  }

  private func loadPeers() async {
    let peers = sections.store.peers
    if peers.available == nil { await peers.probe() }
    if peers.available == true { await peers.load(); await peers.loadAsked() }
  }

  /// "3 connected · 2 waiting for you" (the row's count), "3 connected", or nothing.
  private var peersSummary: String {
    let n = sections.store.peers.peers.filter { !$0.blocked }.count, waiting = sections.store.peers.waitingForYou
    if n == 0 { return "" }
    return waiting > 0 ? String(localized: "\(n) connected · \(waiting) waiting for you") : String(localized: "\(n) connected")
  }

  /// "2 waiting for an answer", or nothing.
  private var askedSummary: String {
    let waiting = sections.store.peers.asked.filter { $0.state == .queued || $0.state == .waiting }.count
    return waiting > 0 ? String(localized: "\(waiting) waiting for an answer") : ""
  }
}

/// The Asks section's detail: Asks, or a Circles screen with Back to the one it was opened from.
struct AsksDetail: View {
  @Bindable var sections: Sections
  private var model: CirclesModel { sections.store.circles }

  var body: some View {
    DetailScroll {
      Group {
        switch sections.asksPart {
        case .asks: AsksPlace(model: model)
        case .askedByMe: AskedByMePlace(model: sections.store.peers)
        case .peers(let r):
          VStack(alignment: .leading, spacing: 12) {
            if !sections.peersBack.isEmpty {
              Button { sections.asksPart = .peers(sections.peersBack.popLast() ?? .home) } label: {
                Label(model.word("cancel"), systemImage: "chevron.left").labelStyle(.iconOnly)
              }
              .buttonStyle(.borderless)
            }
            PeersPlace(model: sections.store.peers, route: r, open: { sections.peersBack.append(r); sections.asksPart = .peers($0) },
                       back: { sections.asksPart = .peers(sections.peersBack.popLast() ?? .home) })
          }
        case .circles(let r):
          VStack(alignment: .leading, spacing: 12) {
            if !sections.circlesBack.isEmpty {
              Button { sections.asksPart = .circles(sections.circlesBack.popLast() ?? .home) } label: {
                Label(model.word("cancel"), systemImage: "chevron.left").labelStyle(.iconOnly)
              }
              .buttonStyle(.borderless)
            }
            CirclesPlace(model: model, route: r, contourName: { id in sections.store.contours.shown?[id: id]?.name },
                         open: { sections.circlesBack.append(r); sections.asksPart = .circles($0) },
                         back: { sections.asksPart = .circles(sections.circlesBack.popLast() ?? .home) })
              .environment(sections.store.peers)
              // the contours' own names, for a circle's "Where answers may come from"
              .task { await sections.store.contours.loadIfNeeded() }
          }
        }
      }
      .padding(24)
      .frame(maxWidth: 820, alignment: .leading)
    }
    // another part, another page: from its top
    .id(sections.asksPart)
  }
}

/// Settings ▸ Circles (Mac): the same screens, in the Settings window.
struct CirclesSettingsTab: View {
  let store: Store
  @State private var route: CirclesRoute = .home
  @State private var backStack: [CirclesRoute] = []

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if !backStack.isEmpty {
          Button { route = backStack.popLast() ?? .home } label: { Label(store.circles.word("cancel"), systemImage: "chevron.left").labelStyle(.iconOnly) }
            .buttonStyle(.borderless)
        }
        CirclesPlace(model: store.circles, route: route, contourName: { store.contours.shown?[id: $0]?.name },
                     open: { backStack.append(route); route = $0 }, back: { route = backStack.popLast() ?? .home })
          .environment(store.peers)
          .task { await store.contours.loadIfNeeded() }
      }
      .padding(20)
    }
  }
}

// feature: peers.pair
/// Settings ▸ Connected Susliks (Mac): the shared screens, in the Settings window.
struct PeersSettingsTab: View {
  let store: Store
  @State private var route: PeersRoute
  @State private var backStack: [PeersRoute]

  init(store: Store, route: PeersRoute = .home) {
    self.store = store
    _route = State(initialValue: route)
    _backStack = State(initialValue: route == .home ? [] : [.home])
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if !backStack.isEmpty {
          Button { route = backStack.popLast() ?? .home } label: { Label(store.circles.word("cancel"), systemImage: "chevron.left").labelStyle(.iconOnly) }
            .buttonStyle(.borderless)
        }
        PeersPlace(model: store.peers, route: route, titled: false, open: { backStack.append(route); route = $0 },
                   back: { route = backStack.popLast() ?? .home })
      }
      .padding(20)
    }
    .freshness([store.peers.peersFresh])
  }
}
