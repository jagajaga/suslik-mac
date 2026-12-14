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
    List(selection: Binding<String?>(get: { sections.asksPart == .asks ? "asks" : "circles" }, set: { p in
      if p == "asks" { sections.asksPart = .asks } else if p == "circles" { sections.circlesBack = []; sections.asksPart = .circles(.home) }
    })) {
      Section {
        SectionListRow(title: model.asksAnswer?["title"]?.string ?? model.word("title.asks"), summary: model.asksRowLine,
                       icon: "questionmark.bubble", count: model.waitingCards.count, probe: "asks list asks")
          .tag("asks")
        SectionListRow(title: model.circlesAnswer?["title"]?.string ?? model.word("title.circles"), summary: model.circlesAnswer?["text"]?.string ?? "",
                       icon: "circle.circle", probe: "asks list circles")
          .tag("circles")
      }
    }
    .listStyle(.sidebar)
    // both rows' titles and lines from the start, whichever part is open, neither waiting for the other
    .task {
      async let circles: Void = model.loadCircles()
      await model.loadAsksPlace()
      await circles
    }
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
          .task { await store.contours.loadIfNeeded() }
      }
      .padding(20)
    }
  }
}
