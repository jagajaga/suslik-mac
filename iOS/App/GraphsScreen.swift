import SwiftUI
import SuslikKit
import SuslikUI

/// The iPhone's Graphs pages: his circles, and Pulse.
enum GraphsPage: String, CaseIterable, Identifiable {
  case circles, pulse
  var id: String { rawValue }
  var title: String {
    switch self {
    case .circles: String(localized: "Circles")
    case .pulse: String(localized: "Pulse")
    }
  }
}

// feature: graphs, graphs.circles.zoom, graphs.circles.lines, graphs.circles.names
// iOS only: the iPhone's Graphs: his circles on the shared canvas (SuslikUI's GraphCanvas, the Mac's own; pinch to
// zoom in and see more people by rank, drag to move, tap a person to open them, tap a circle to zoom to its people,
// tap a line for why they are tied, long-press for actions), and Pulse. The Mac shows its views in a sidebar column.
struct GraphsScreen: View {
  let store: Store
  @State private var page: GraphsPage
  @State private var circles: GraphAnswer?
  @State private var layout: GraphLayout?
  @State private var pulse: PulseAnswer?
  @State private var problem: GraphProblem?
  @State private var canvas = GraphCanvasModel(slack: .finger, tapOpens: true, fitsShown: true)
  @State private var picked: GraphPick?
  @State private var shownCount: Int?
  @State private var held: GraphPick?
  @State private var person: PersonRoute?
  @State private var sheet: PhoneCircleSheet?
  @State private var list = false
  @State private var cardHeight: CGFloat = 0
  @State private var namer = PhoneCircleNamer()

  init(store: Store) {
    self.store = store
    // The captures' Pulse ("-screen graphs-pulse").
    _page = State(initialValue: PhoneLaunch.current.screen == "graphs-pulse" ? .pulse : .circles)
  }

  var body: some View {
    VStack(spacing: 0) {
      Picker("Show", selection: $page) { ForEach(GraphsPage.allCases) { Text($0.title).tag($0) } }
        .pickerStyle(.segmented).labelsHidden()
        .padding(.horizontal, 16).padding(.vertical, 8)
      switch page {
      case .circles:
        circlesPage
      case .pulse:
        ScrollView {
          VStack(alignment: .leading, spacing: 14) { if let pulse { pulsePage(pulse) } }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .refreshable { await load(force: true) }
      }
    }
    .overlay {
      if let problem, shown == nil { GraphsProblem(problem: problem) }
      else if shown == nil { ProgressView() }
    }
    .navigationTitle("Graphs")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if page == .circles, let a = circles, !a.groups.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          Button { list = true } label: { Image(systemName: "list.bullet") }.accessibilityLabel("Circles")
        }
      }
    }
    .task(id: page) { await load(force: false) }
    .navigationDestination(item: $person) { PersonScreen(store: store, route: $0) }
    .sheet(isPresented: $list) { if let a = circles { circleList(a) } }
    .sheet(item: $sheet) { s in
      if let a = circles, let g = a.groups.first(where: { $0.key == s.key }) {
        switch s {
        case .rename: CircleRenameSheet(group: g, model: namer).presentationDetents([.medium])
        case .madeOf: NavigationStack { CircleMadeOfSheet(answer: a, group: g) }
        }
      }
    }
    .confirmationDialog(held.flatMap { p in circles.map { GraphPhoneAction.title(of: p, in: $0) } } ?? "", isPresented: Binding(get: { held != nil }, set: { if !$0 { held = nil } }),
                        titleVisibility: .visible, presenting: held) { p in
      ForEach(circles.map { GraphPhoneAction.actions(for: p, in: $0) } ?? [], id: \.self) { a in
        Button(a.title) { act(a) }
      }
    }
    .sensoryFeedback(.impact(weight: .medium), trigger: held) { _, new in new != nil }
  }

  private var shown: Any? { page == .circles ? circles as Any? : pulse as Any? }

  // MARK: circles

  @ViewBuilder private var circlesPage: some View {
    if let a = circles, let layout {
      if a.groups.isEmpty && a.nodes.isEmpty {
        ContentUnavailableView("No Circles Yet", systemImage: "circle.hexagongrid",
                               description: Text("They come from your group chats, meetings and workplaces."))
      } else {
        GraphCanvas(answer: a, layout: layout, selection: picked, insets: GraphInsets(top: 40, left: 12, bottom: 16, right: 12),
                    cover: picked == nil ? nil : .bottom(cardHeight + 12), model: canvas,
                    pick: { picked = $0 }, open: open, shown: { shownCount = $0 }, longPress: { p, _ in held = p })
          .overlay(alignment: .top) { stats(a) }
          .overlay(alignment: .bottomTrailing) { if picked == nil { GraphFitButton(canvas: canvas) } }
          .overlay(alignment: .bottom) {
            if let p = picked {
              GraphPickCard(pick: p, answer: a, close: { picked = nil }, act: act)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                .padding(.horizontal, 12).padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
          }
          .animation(.snappy, value: picked)
          .ignoresSafeArea(.container, edges: .bottom)
      }
    }
  }

  /// What is drawn of how much, and how many are on screen at this zoom.
  private func stats(_ a: GraphAnswer) -> some View {
    let shown = shownCount.map { GraphText.shown($0, of: a.nodes.count) }
    let line = [GraphText.stats(a), shown].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    // The whole line where it fits; on a narrow phone how many are on screen (what zooming changes) is what stays.
    return ViewThatFits(in: .horizontal) {
      Text(line).lineLimit(1)
      Text(shown ?? line).lineLimit(1)
      Text(shown ?? line).lineLimit(1).minimumScaleFactor(0.8)
    }
    .font(.footnote).foregroundStyle(.secondary)
      .padding(.horizontal, 12).padding(.vertical, 6)
      .glassEffect(.regular, in: .capsule)
      .padding(.top, 4)
      .allowsHitTesting(false)
  }

  private func open(_ n: GraphNode) {
    if let id = n.personId, n.kind != .you { person = PersonRoute(id: id, name: n.name) } else { picked = .node(n.id) }
  }

  private func act(_ a: GraphPhoneAction) {
    held = nil
    switch a {
    case .open(let id, let name): person = PersonRoute(id: id, name: name)
    case .showTies(let id): picked = .node(id)
    case .showCircle(let id): picked = .group(id)
    case .showTie(let id): picked = .edge(id)
    case .rename(let key): namer.renameError = nil; sheet = .rename(key)
    case .madeOf(let key): sheet = .madeOf(key)
    }
  }

  /// His circles as a list (the toolbar's button): a circle picked zooms the canvas to its people.
  private func circleList(_ a: GraphAnswer) -> some View {
    NavigationStack {
      List(a.groups, id: \.circleId) { g in
        Button {
          list = false
          picked = .group(g.circleId)
        } label: {
          HStack(alignment: .top, spacing: 12) {
            GraphDot(slot: g.color, size: 12).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
              Text(GraphText.circleTitle(g)).font(.headline).lineLimit(2)
              Text(GraphText.circleAbout(g)).font(.subheadline).foregroundStyle(.secondary)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
      .navigationTitle("Circles")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { list = false } } }
    }
    .presentationDetents([.medium, .large])
  }

  // MARK: pulse

  @ViewBuilder private func pulsePage(_ p: PulseAnswer) -> some View {
    ForEach(p.lagging(sources: MemorySourceStates.current), id: \.source) { lag in
      GraphCard(padding: 12) {
        Label {
          Text("\(GraphText.source(lag.source)) data ends \(GraphText.day(lag.asOf)), so people you talk to there look quieter than they are.")
            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
      }
    }
    ForEach(PulseList.allCases) { list in
      let rows = list.items(p)
      GraphCard(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 6) {
            Image(systemName: list.icon).foregroundStyle(list == .lately ? Color.secondary : list.tint)
            Text(list.title).font(.headline)
            Spacer()
            Text("\(rows.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
          }
          .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
          if rows.isEmpty {
            Text("Nobody here now.").foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 14)
          }
          ForEach(rows) { item in
            Divider().padding(.leading, 52)
            NavigationLink(value: PersonRoute(id: item.id, name: item.name)) {
              PulseRowContent(item: item, list: list)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
    let sources = p.asOf.sorted { $0.key < $1.key }.map { "\(GraphText.source($0.key)) \(GraphText.day($0.value))" }
    Text("Data up to: \(sources.joined(separator: " · ")). An active day is a day with a message, an email or a meeting with them.")
      .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }

  // MARK: loading

  private func load(force: Bool) async {
    guard force || shown == nil else { return }
    do {
      if let info = try? await store.backend.graphsInfo(), !info.enabled { problem = .notSetUp; return }
      switch page {
      case .circles:
        // Everyone the server ranks: the canvas reveals them as he zooms in. Laid out once, off the main thread.
        let a = try await store.backend.graph(.network(limit: GraphQuery.networkLimit))
        let l = await Task.detached(priority: .userInitiated) { GraphLayout.make(a) }.value
        circles = a; layout = l
        namer.renamed = { n in circles = circles?.renamed(n) }
        captureState(a, l)
      case .pulse: pulse = try await store.backend.graphPulse()
      }
      problem = nil
    } catch where !GraphProblem.isCancellation(error) {
      problem = GraphProblem(error)
    } catch {}
    namer.backend = store.backend
  }

  /// The captures' circles: "-screen graphs-circle" (the biggest circle picked), "graphs-zoomed" (2.2× in), "graphs-tie".
  private func captureState(_ a: GraphAnswer, _ l: GraphLayout) {
    switch PhoneLaunch.current.screen {
    case "graphs-circle":
      picked = a.groups.max { a.ownMembers(of: $0.circleId).count < a.ownMembers(of: $1.circleId).count }.map { .group($0.circleId) }
    case "graphs-zoomed":
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 600_000_000)
        canvas.zoom(toLevel: 2.2)
      }
    case "graphs-tie":
      picked = a.edges.filter(\.strong).max { $0.weight < $1.weight }.map { .edge($0.id) }
    default: break
    }
  }
}

// iOS only: back to the whole picture once he zoomed in (the Mac has its zoom buttons and ⌘0). Its own view: the zoom
// changes every frame of a pinch, and only this button reads it.
private struct GraphFitButton: View {
  let canvas: GraphCanvasModel
  var body: some View {
    if canvas.zoomLevel > 1.05 {
      Button { canvas.fit(animated: true) } label: {
        Image(systemName: "arrow.down.right.and.arrow.up.left").font(.body.weight(.semibold)).frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .glassEffect(.regular.interactive(), in: .circle)
      .accessibilityLabel("Show All")
      .padding(16)
    }
  }
}

/// The iPhone's circle sheets: his own name for it, what it is made of (by the circle's key).
enum PhoneCircleSheet: Identifiable, Hashable {
  case rename(String)
  case madeOf(String)
  var key: String { switch self { case .rename(let k), .madeOf(let k): k } }
  var id: String { switch self { case .rename(let k): "rename:" + k; case .madeOf(let k): "made:" + k } }
}

/// Renames a circle for the shared rename sheet (feature: graphs.circles.names): the gateway keeps the name, the
/// canvas shows it at once.
@MainActor @Observable final class PhoneCircleNamer: CircleRenaming {
  var renaming: String?
  var renameError: String?
  @ObservationIgnored var backend: (any Backend)?
  @ObservationIgnored var renamed: (GraphCircleName) -> Void = { _ in }

  func renameCircle(key: String, name: String?) async -> Bool {
    guard let backend else { return false }
    renaming = key
    defer { renaming = nil }
    do {
      let n = try await backend.renameCircle(key: key, name: name)
      renameError = nil
      renamed(n)
      return true
    } catch {
      renameError = PlainReason.of(error)
      return false
    }
  }
}

/// What a long press offers (feature: graphs.circles.zoom, graphs.circles.lines, graphs.circles.names): a person's
/// page and ties, a circle's people, name and make-up, a line's evidence and its two people.
enum GraphPhoneAction: Hashable {
  case open(String, String)
  case showTies(String)
  case showCircle(Int)
  case showTie(String)
  case rename(String)
  case madeOf(String)

  var title: String {
    switch self {
    case .open(_, let name): String(localized: "Open \(name)")
    case .showTies: String(localized: "Show Their Ties")
    case .showCircle: String(localized: "Show Its People")
    case .showTie: String(localized: "Why They Are Tied")
    case .rename: String(localized: "Rename Circle…")
    case .madeOf: String(localized: "What This Circle Is Made Of")
    }
  }

  static func title(of p: GraphPick, in a: GraphAnswer) -> String {
    switch p {
    case .node(let id): a.node(id).map { $0.kind == .you ? String(localized: "You") : $0.name } ?? ""
    case .group(let id): a.circle(id).map(GraphText.circleTitle) ?? ""
    case .edge(let id): a.edges.first { $0.id == id }.map { e in [e.source, e.target].map { a.node($0)?.name ?? $0 }.joined(separator: " — ") } ?? ""
    }
  }

  static func actions(for p: GraphPick, in a: GraphAnswer) -> [GraphPhoneAction] {
    switch p {
    case .node(let id):
      guard let n = a.node(id) else { return [] }
      var out: [GraphPhoneAction] = []
      if let pid = n.personId, n.kind != .you { out.append(.open(pid, n.name)) }
      if !a.edges(of: id).isEmpty { out.append(.showTies(id)) }
      return out
    case .group(let id):
      guard let g = a.circle(id) else { return [] }
      var out: [GraphPhoneAction] = [.showCircle(id)]
      if g.renamable, let k = g.key { out.append(.rename(k)) }
      if let k = g.key, a.ranked { out.append(.madeOf(k)) }
      return out
    case .edge(let id):
      guard let e = a.edges.first(where: { $0.id == id }) else { return [] }
      var out: [GraphPhoneAction] = [.showTie(id)]
      for end in [e.source, e.target] {
        if let n = a.node(end), let pid = n.personId, n.kind != .you { out.append(.open(pid, n.name)) }
      }
      return out
    }
  }
}

// iOS only: what is picked on the iPhone's canvas, in a card along its bottom (the Mac's floating details panel is
// beside its canvas): a circle's name and its actions, a line's two people and why they are tied, a person.
struct GraphPickCard: View {
  let pick: GraphPick
  let answer: GraphAnswer
  let close: () -> Void
  let act: (GraphPhoneAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        dot.padding(.top, 4)
        VStack(alignment: .leading, spacing: 2) {
          Text(GraphPhoneAction.title(of: pick, in: answer)).font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
          if let s = subtitle { Text(s).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
        }
        Spacer(minLength: 0)
        Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.hierarchical) }
          .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close")
      }
      detail
      let actions = GraphPhoneAction.actions(for: pick, in: answer).filter(\.isButton)
      if !actions.isEmpty {
        // All the buttons in a row where they fit; otherwise the first and the rest under More.
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            members
            ForEach(actions, id: \.self) { a in Button(a.title) { act(a) }.buttonStyle(.bordered) }
          }
          HStack(spacing: 8) {
            members
            Menu {
              ForEach(actions, id: \.self) { a in Button(a.title) { act(a) } }
            } label: { Label("More", systemImage: "ellipsis") }
              .buttonStyle(.bordered)
          }
        }
        .controlSize(.small)
      }
    }
    .padding(14)
    .frame(maxWidth: 560, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
  }

  @ViewBuilder private var members: some View {
    if case .group(let id) = pick, let g = answer.circle(id) {
      NavigationLink { CircleScreen(answer: answer, group: g) } label: { Text("Who Is in It") }.buttonStyle(.bordered)
    }
  }

  @ViewBuilder private var dot: some View {
    switch pick {
    case .node(let id): GraphDot(slot: answer.node(id)?.group ?? -1, size: 12)
    case .group(let id): GraphDot(slot: answer.circle(id)?.color ?? -1, size: 12)
    case .edge: Image(systemName: "line.diagonal").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
    }
  }

  private var subtitle: String? {
    switch pick {
    case .node(let id):
      guard let n = answer.node(id) else { return nil }
      let cs = n.meta.circles.compactMap { answer.circle($0).map(GraphText.circleTitle) }
      return cs.isEmpty ? nil : cs.joined(separator: " · ")
    case .group(let id): return answer.circle(id).map(GraphText.circleAbout)
    case .edge(let id): return answer.edges.first { $0.id == id }.map { GraphText.strength($0.strong) }
    }
  }

  @ViewBuilder private var detail: some View {
    if case .edge(let id) = pick, let e = answer.edges.first(where: { $0.id == id }) {
      // As tall as what it says (the tie stays in sight above the card), scrolling past 200 points.
      ViewThatFits(in: .vertical) {
        why(e)
        ScrollView { why(e) }.scrollBounceBehavior(.basedOnSize)
      }
      // Its own height up to 200 (not 200 whatever it says: the card would stand tall and empty over the tie).
      .frame(maxHeight: 200, alignment: .top)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private func why(_ e: GraphEdge) -> some View {
    if e.evidence.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(GraphText.evidence(e), id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      GraphEvidenceList(evidence: e.evidence)
    }
  }
}

extension GraphPhoneAction {
  /// The card's buttons: what the card itself does not already show.
  var isButton: Bool {
    switch self {
    case .open, .rename, .madeOf: true
    case .showTies, .showCircle, .showTie: false
    }
  }
}

// feature: graphs
// iOS only: one circle on its own screen (the Mac shows it in the floating details panel over its canvas): what it is,
// where its name comes from, and its people, most important first, each opening their page.
struct CircleScreen: View {
  let answer: GraphAnswer
  let group: GraphGroup

  var body: some View {
    let members = answer.members(of: group.circleId).compactMap { answer.node($0) }
    List {
      Section {
        HStack(spacing: 12) {
          GraphDot(slot: group.color, size: 14)
          VStack(alignment: .leading, spacing: 2) {
            Text(group.label).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(GraphText.circleAbout(group)).font(.subheadline).foregroundStyle(.secondary)
          }
        }
        if let s = GraphText.circleSubtitle(group) { Text(s).font(.subheadline).foregroundStyle(.secondary) }
        if let s = GraphText.nameSource(group) { Text(s).font(.footnote).foregroundStyle(.secondary) }
      }
      if !group.places.isEmpty {
        Section("Where") { ForEach(group.places, id: \.self) { Text(GraphText.place($0)) } }
      }
      Section("People") {
        ForEach(members) { n in
          let row = HStack(spacing: 12) {
            Badge(text: PeopleBook.initials(n.name), color: Badge.color(n.personId ?? n.id), size: 36)
            VStack(alignment: .leading, spacing: 2) {
              Text(n.name).lineLimit(1)
              let line = GraphText.memberLine(n, circle: group.circleId, in: answer)
              if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
          }
          if let id = n.personId { NavigationLink(value: PersonRoute(id: id, name: n.name)) { row } } else { row }
        }
      }
    }
    .navigationTitle(GraphText.circleTitle(group))
    .navigationBarTitleDisplayMode(.inline)
  }
}

// iOS only: why Graphs shows nothing (the Mac's GraphProblemView offers its sidebar's search and its choices).
private struct GraphsProblem: View {
  let problem: GraphProblem
  var body: some View {
    switch problem {
    case .notSetUp: ContentUnavailableView("Graphs Are Not Set Up on This Server", systemImage: "point.3.connected.trianglepath.dotted")
    case .notOwner: ContentUnavailableView("Only the Owner Can See This", systemImage: "lock")
    case .restarting: ContentUnavailableView("Graphs Are Restarting", systemImage: "hourglass", description: Text("Pull down to try again in a minute."))
    case .offline(let m), .failed(let m), .other(let m), .unknownPerson(let m), .ambiguous(let m, _):
      ContentUnavailableView("Can't Load Graphs", systemImage: "exclamationmark.triangle", description: Text(m))
    }
  }
}
