import SwiftUI
import SuslikKit

// MARK: the section's two looks

// feature: graphs
/// The section's card: a quiet filled rounded rectangle with a hairline, the app's card look (Pulse's lists, Data
/// Health's sources and issues). The Graphs views use this one, never their own (GraphsComponentGuardTests).
struct GraphCard<Content: View>: View {
  var padding: CGFloat = 14
  @ViewBuilder let content: Content
  var body: some View {
    content
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
  }
}

/// A panel floating over a graph (its controls, legend, details, zoom), in the system's glass as the map's place card.
struct GraphPanel<Content: View>: View {
  var padding: CGFloat = 12
  @ViewBuilder let content: Content
  var body: some View {
    content
      .padding(padding)
      // A wash of the window's colour under the glass: text stays readable over a busy graph's lines.
      .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .windowBackgroundColor).opacity(0.85)))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
      .glassEffect(.regular, in: .rect(cornerRadius: 14))
  }
}

/// A topic on a thread or a meeting: a small tinted capsule.
struct GraphTag: View {
  let text: String
  var body: some View {
    Text(text)
      .font(.caption)
      .lineLimit(1)
      .padding(.horizontal, 7).padding(.vertical, 2)
      .background(Capsule().fill(Color.accentColor.opacity(0.12)))
      .foregroundStyle(.primary)
  }
}

/// A dot as the canvas draws it, for the legend and the details.
struct GraphDot: View {
  let slot: Int
  var kind: GraphNode.Kind = .person
  var size: CGFloat = 10
  var body: some View {
    let c = GraphColors.color(slot)
    switch kind {
    case .place, .meeting: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(c).frame(width: size, height: size)
    case .topic: Circle().fill(c.opacity(0.28)).overlay(Circle().strokeBorder(c, lineWidth: 2)).frame(width: size, height: size)
    default: Circle().fill(c).frame(width: size, height: size)
    }
  }
}

// MARK: list column

/// What the list column lists: a view, a person looked at lately, a person found by the search.
enum GraphListItem: Hashable {
  case tab(GraphTab)
  case recent(String)
  case found(String)
}

/// The section's views, the people looked at lately, and the search for someone (in the view on screen: How You
/// Know shows how you know them, the others their network).
struct GraphsList: View {
  @Bindable var sections: Sections
  @State private var search = ""
  @State private var found: [GraphRef] = []
  @FocusState private var searchFocused: Bool

  private var model: GraphsModel { sections.graphs }

  var body: some View {
    List(selection: Binding<GraphListItem?>(get: { .tab(model.tab) }, set: { pick($0) })) {
      if !search.trimmingCharacters(in: .whitespaces).isEmpty {
        Section(model.tab == .intro ? String(localized: "How You Know…") : String(localized: "Network of…")) {
          ForEach(found, id: \.id) { p in personRow(p).tag(GraphListItem.found(p.id)) }
        }
      } else {
        Section {
          ForEach(GraphTab.allCases) { t in
            Label {
              VStack(alignment: .leading, spacing: 1) {
                Text(t.title).lineLimit(1)
                Text(summary(t)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
            } icon: { Image(systemName: t.icon) }
            .badge(t == .health ? model.issues.value?.count ?? 0 : 0)
            .padding(.vertical, 2)
            .tag(GraphListItem.tab(t))
          }
        }
        if !model.recent.isEmpty {
          Section("Recent") {
            ForEach(model.recent, id: \.id) { p in personRow(p).tag(GraphListItem.recent(p.id)) }
          }
        }
      }
    }
    .listStyle(.sidebar)
    .overlay {
      if !search.trimmingCharacters(in: .whitespaces).isEmpty, found.isEmpty {
        ContentUnavailableView.search(text: search)
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search People")
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
    .task(id: search) {
      let q = search.trimmingCharacters(in: .whitespaces)
      guard !q.isEmpty else { found = []; return }
      try? await Task.sleep(nanoseconds: 200_000_000)
      found = await people(matching: q)
    }
    // The issue count beside Data Health, and the circles' summary.
    .task { await model.load(.health) }
  }

  private func personRow(_ p: GraphRef) -> some View {
    HStack(spacing: 8) {
      Badge(text: PeopleBook.initials(p.name), color: Badge.color(p.id), size: 24)
      Text(p.name).lineLimit(1)
    }
    .contextMenu {
      Button("Show Their Network") { model.showPerson(p.id, name: p.name) }
      Button("How You Know Them") { model.showIntro(to: p.id, name: p.name) }
      Button("Open in People") { NotificationCenter.default.post(name: .suslikShow, object: "person:\(p.id)") }
      if model.recent.contains(where: { $0.id == p.id }) {
        Divider()
        Button("Remove from Recent") { model.recent.removeAll { $0.id == p.id } }
      }
    }
  }

  private func pick(_ item: GraphListItem?) {
    switch item {
    case .tab(let t)?: model.tab = t
    case .recent(let id)?, .found(let id)?:
      let name = (found + model.recent).first { $0.id == id }?.name
      if model.tab == .intro { model.showIntro(to: id, name: name, from: model.introFrom) } else { model.showPerson(id, name: name) }
      search = ""
    case nil: break
    }
  }

  /// Who [q] can be: the people drawn already (instant), then the registry's.
  private func people(matching q: String) async -> [GraphRef] {
    var out: [GraphRef] = []
    var seen = Set<String>()
    for laid in [model.circles.value, model.person.value, model.intro.value].compactMap({ $0 }) {
      for n in laid.answer.nodes where (n.kind == .person) && n.id.hasPrefix("p_") && n.name.localizedCaseInsensitiveContains(q) {
        if seen.insert(n.id).inserted { out.append(GraphRef(id: n.id, name: n.name)) }
      }
    }
    for p in (try? await model.backend.searchPeople(q, limit: 20)) ?? [] where seen.insert(p.id).inserted {
      out.append(GraphRef(id: p.id, name: p.name))
    }
    return Array(out.prefix(30))
  }

  /// A view's second line: what it shows now, or what it is for.
  private func summary(_ t: GraphTab) -> String {
    switch t {
    case .intro: return model.intro.value?.answer.subject?.name ?? String(localized: "Who can introduce you")
    case .pulse:
      guard let p = model.pulse.value else { return String(localized: "Who is new, who you drifted from") }
      return String(localized: "\(p.rising.count) new · \(p.fading.count) fading")
    case .circles:
      guard let c = model.circles.value?.answer else { return String(localized: "Your worlds and who links them") }
      return GraphText.circles(Int(c.metrics["circles"] ?? Double(c.groups.count)))
    case .person: return model.person.value?.answer.subject?.name ?? String(localized: "Anyone's ties")
    case .meetings: return String(localized: "Last \(model.meetingsDays) days")
    case .health:
      guard let h = model.health.value else { return String(localized: "What is off in your data") }
      let behind = h.sources.filter(\.isStale)
      return behind.isEmpty ? String(localized: "Imports up to date") : String(localized: "\(GraphText.source(behind[0].id, label: behind[0].label)) is behind")
    }
  }
}

// MARK: detail column

struct GraphsDetail: View {
  @Bindable var sections: Sections
  var body: some View {
    switch sections.graphs.tab {
    case .pulse: PulsePage(sections: sections)
    case .health: HealthPage(sections: sections)
    case let t: GraphPage(sections: sections, tab: t).id(t)
    }
  }
}

/// A graph filling the detail column, its controls, legend, details and zoom floating over it.
struct GraphPage: View {
  @Bindable var sections: Sections
  let tab: GraphTab
  @State private var control = GraphCanvasControl()
  @State private var legendHover: Int?
  /// nil: open where there is room for it, folded in a narrow column.
  @State private var legendOpen: Bool?
  @State private var width: CGFloat = 900
  @State private var height: CGFloat = 640
  /// The legend's width while it is open: the graph is fitted beside it, not under it.
  @State private var legendWidth: CGFloat = 0
  /// Circles: how many people the canvas shows at its zoom.
  @State private var shownCount: Int?
  /// Circles: the sheet open over the page (a rename, what a circle is made of).
  @State private var circleSheet: CircleSheet?

  private var model: GraphsModel { sections.graphs }
  private var load: GraphLoad<LaidOut> { model.graph(tab) }
  /// Room for the details beside the graph (top right); in a narrower column they sit along its bottom instead.
  private var wide: Bool { width >= 640 }

  var body: some View {
    ZStack {
      Color(nsColor: GraphCanvasView.background)
      if let laid = load.value, tab == .meetings, !laid.answer.threads.isEmpty || !laid.answer.loose.isEmpty {
        // The storylines (a newer server): rows on a time axis, not a graph.
        GraphThreadsPage(answer: laid.answer, days: model.meetingsDays, model: model)
      } else if let laid = load.value, !laid.answer.nodes.isEmpty {
        VStack(spacing: 0) {
          GraphCanvas(answer: laid.answer, layout: laid.layout, selection: model.picked[tab], highlightGroup: legendHover,
                      insets: EdgeInsets(top: hasBar ? 64 : 16, leading: hasLegend && (legendOpen ?? wideLegend) ? legendWidth + 24 : 16, bottom: 16, trailing: 16),
                      cover: model.picked[tab] == nil ? nil : wide ? .trailing(panelWidth + 24) : .bottom(dockHeight + 24), control: control,
                      pick: { model.picked[tab] = $0 }, open: open, shown: { shownCount = $0 })
            .overlay(alignment: wide ? .topTrailing : .bottom) { side(laid.answer).padding(12) }
            .overlay(alignment: .bottomLeading) { if hasLegend, wide || model.picked[tab] == nil { legend(laid.answer).padding(12) } }
            .overlay(alignment: .bottomTrailing) { if wide || model.picked[tab] == nil { zoom.padding(12) } }
          // How you know them, in words, under the drawing (where you talk, who can introduce you, the chain).
          if tab == .intro, laid.answer.summary != nil {
            Divider()
            ScrollView {
              PathSummary(answer: laid.answer, model: model, columns: width >= 560, pick: { model.picked[tab] = $0 })
                .padding(.horizontal, 20).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Little to draw (nothing but the two of them): the words are the answer, so they get the room.
            .frame(height: laid.answer.nodes.count <= 4 ? max(220, height * 0.58) : min(260, max(150, height * 0.34)))
            .background(Color(nsColor: .windowBackgroundColor))
          }
        }
      } else if load.loading {
        ProgressView()
      } else if let p = load.problem {
        GraphProblemView(problem: p, tab: tab, model: model)
      } else if let laid = load.value {
        ContentUnavailableView(empty(laid.answer), systemImage: tab.icon)
      } else if tab == .person {
        ContentUnavailableView("Whose network?", systemImage: tab.icon, description: Text("Search for someone in the list, or double-click a person in any graph."))
      } else if tab == .intro {
        ContentUnavailableView("Who can introduce you?", systemImage: tab.icon,
                               description: Text("Search for someone in the list: the chats and groups you share, the people you both know, or the shortest chain to them."))
      }
    }
    .overlay(alignment: .topLeading) { if hasBar { bar.padding(12) } }
    .onGeometryChange(for: CGSize.self) { $0.size } action: { width = $0.width; height = $0.height }
    .navigationTitle(load.value.map { GraphText.title($0.answer) } ?? tab.title)
    .navigationSubtitle(subtitle)
    .sheet(item: $circleSheet) { sheet in
      switch sheet {
      case .rename(let key): if let g = load.value?.answer.groups.first(where: { $0.key == key }) { CircleRenameSheet(group: g, model: model) }
      case .madeOf(let key): if let a = load.value?.answer, let g = a.groups.first(where: { $0.key == key }) { CircleMadeOfSheet(answer: a, group: g) }
      }
    }
    .task(id: "\(tab.rawValue):\(model.personKey ?? ""):\(model.introFrom ?? "")>\(model.introTo ?? ""):\(model.meetingsDays):\(load.key.isEmpty)") {
      await model.load(tab)
    }
  }

  /// Under the title: what is drawn of how much; for the circles, how many are on screen at this zoom.
  private var subtitle: String {
    guard let a = load.value?.answer else { return "" }
    let stats = GraphText.stats(a)
    guard a.ranked, let n = shownCount else { return stats }
    return [stats, GraphText.shown(n, of: a.nodes.count)].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private var hasBar: Bool { tab != .circles }
  /// Circles have a legend of their own over the graph; the path's colours are told by its summary's headings, the
  /// meetings' by the bar.
  private var hasLegend: Bool { tab == .circles || tab == .person }
  /// Room to keep the legend open beside the graph.
  private var wideLegend: Bool { width >= 760 }

  private func open(_ n: GraphNode) {
    if let id = n.personId { model.showPerson(id, name: n.kind == .place ? nil : n.name) }
    else if let l = n.link { Sections.follow(l) }
  }

  private func empty(_ a: GraphAnswer) -> String {
    switch tab {
    case .meetings: String(localized: "No meetings in the last \(model.meetingsDays) days")
    default: String(localized: "No ties yet")
    }
  }

  // MARK: the bar

  @ViewBuilder private var bar: some View {
    GraphPanel(padding: 8) {
      HStack(spacing: 10) {
        switch tab {
        case .intro:
          Text("From").foregroundStyle(.secondary)
          Menu {
            Button("You") { model.introFrom = nil }
            if !model.recent.isEmpty {
              Divider()
              ForEach(model.recent.filter { $0.id != model.introTo }, id: \.id) { p in Button(p.name) { model.introFrom = p.id } }
            }
          } label: { Text(model.introFrom.flatMap(name) ?? String(localized: "You")) }
            .fixedSize()
          Image(systemName: "arrow.right").foregroundStyle(.secondary)
          Text("To").foregroundStyle(.secondary)
          personMenu(current: model.introTo) { model.showIntro(to: $0.id, name: $0.name, from: model.introFrom) }
        case .person:
          personMenu(current: model.personKey) { model.showPerson($0.id, name: $0.name) }
          if let s = load.value?.answer.subject {
            Button("How You Know Them") { model.showIntro(to: s.id, name: s.name) }
          }
        case .meetings:
          Picker("Meetings of the last", selection: Binding(get: { model.meetingsDays }, set: { model.meetingsDays = $0 })) {
            ForEach([14, 30, 60, 180], id: \.self) { d in Text("\(d) days").tag(d) }
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize()
          if width >= 620, let a = load.value?.answer, a.threads.isEmpty {
            // What the shapes are: meetings, people, topics.
            ForEach(a.groups.filter { $0.color >= 0 }, id: \.id) { g in
              HStack(spacing: 5) {
                GraphDot(slot: g.color, kind: kind(of: g, in: a), size: 9)
                Text(GraphText.meetingsGroup(g)).font(.callout).foregroundStyle(.secondary)
              }
            }
          }
        default: EmptyView()
        }
        if load.loading && load.value != nil { ProgressView().controlSize(.small) }
        else if load.value?.answer.stale == true { Text("Updating…").font(.caption).foregroundStyle(.secondary) }
      }
      .controlSize(.regular)
    }
  }

  private func name(_ id: String) -> String? {
    (model.recent.first { $0.id == id }?.name) ?? load.value?.answer.node(id)?.name
  }

  /// The person shown, and the others looked at lately; Search… goes to the list's search field.
  private func personMenu(current: String?, pick: @escaping (GraphRef) -> Void) -> some View {
    Menu {
      ForEach(model.recent.filter { $0.id != current }, id: \.id) { p in Button(p.name) { pick(p) } }
      if !model.recent.isEmpty { Divider() }
      Button("Search…") { NotificationCenter.default.post(name: .suslikSearch, object: nil) }
    } label: {
      Text(current.flatMap { load.value?.answer.subject?.id == $0 ? load.value?.answer.subject?.name : name($0) } ?? String(localized: "Someone…"))
    }
    .fixedSize()
  }

  // MARK: legend and zoom

  @ViewBuilder private func legend(_ a: GraphAnswer) -> some View {
    let groups = legendGroups(a)
    if !groups.isEmpty {
      GraphPanel(padding: 10) {
        VStack(alignment: .leading, spacing: 6) {
          Button { withAnimation(.snappy) { legendOpen = !(legendOpen ?? wideLegend) } } label: {
            HStack(spacing: 4) {
              Text(a.view == "network" || a.view == "person" ? String(localized: "Circles") : String(localized: "Legend")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
              Image(systemName: legendOpen ?? wideLegend ? "chevron.down" : "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          if legendOpen ?? wideLegend {
            ForEach(groups, id: \.id) { g in
              let picked = model.picked[tab] == .group(g.circleId)
              Button {
                // A circle's row zooms to it (again: back to the whole picture).
                guard g.color >= 0 || a.ranked else { return }
                model.picked[tab] = picked ? nil : .group(g.circleId)
              } label: {
                HStack(spacing: 7) {
                  GraphDot(slot: g.color, kind: kind(of: g, in: a))
                  Text(g.label).lineLimit(1).truncationMode(.tail).fontWeight(picked ? .semibold : .regular)
                  Spacer(minLength: 6)
                  if let n = g.size { Text("\(n)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .font(.callout)
              .onHover { on in legendHover = on && g.color >= 0 ? g.color : (legendHover == g.color ? nil : legendHover) }
              .help(legendHelp(g))
            }
          }
        }
        .frame(maxWidth: 300, alignment: .leading)
      }
      .fixedSize(horizontal: true, vertical: false)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { legendWidth = $0 }
    }
  }

  private func legendHelp(_ g: GraphGroup) -> String {
    if let t = GraphText.circleSubtitle(g) { return t }
    return g.places.isEmpty ? g.label : g.places.prefix(4).map(GraphText.place).joined(separator: "\n")
  }

  /// The coloured circles one by one; the grey ones (many small circles) as one row.
  private func legendGroups(_ a: GraphAnswer) -> [GraphGroup] {
    let coloured = a.groups.filter { $0.color >= 0 && (($0.shown ?? 1) > 0) }
    let grey = a.groups.filter { $0.color < 0 }
    guard !grey.isEmpty, a.view == "network" else { return coloured }
    return coloured + [GraphGroup(id: -1, label: String(localized: "Other circles"), color: -1, size: grey.compactMap(\.size).reduce(0, +))]
  }

  private func kind(of g: GraphGroup, in a: GraphAnswer) -> GraphNode.Kind {
    a.nodes.first { $0.group == g.color && $0.kind != .you }?.kind ?? .person
  }

  private var zoom: some View {
    GraphPanel(padding: 4) {
      VStack(spacing: 2) {
        Button { control.zoomIn() } label: { Image(systemName: "plus").frame(width: 24, height: 22) }.help("Zoom In")
        Divider().frame(width: 20)
        Button { control.zoomOut() } label: { Image(systemName: "minus").frame(width: 24, height: 22) }.help("Zoom Out")
        Divider().frame(width: 20)
        Button { control.fit() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 24, height: 22) }.help("Fit the Graph")
      }
      .buttonStyle(.borderless)
    }
  }

  // MARK: the side: details, or the path's summary

  @ViewBuilder private func side(_ a: GraphAnswer) -> some View {
    switch model.picked[tab] {
    case .node(let id)? where a.node(id) != nil:
      panel { NodeDetails(answer: a, node: a.node(id)!, model: model, pick: { model.picked[tab] = $0 }) }
    case .edge(let id)?:
      if let e = a.edges.first(where: { $0.id == id }) { panel { EdgeDetails(answer: a, edge: e, model: model, pick: { model.picked[tab] = $0 }) } }
    case .group(let id)?:
      if let g = a.groups.first(where: { ($0.circle ?? $0.id) == id }) {
        panel { CircleDetails(answer: a, group: g, pick: { model.picked[tab] = $0 }, sheet: { circleSheet = $0 }) }
      }
    default:
      EmptyView()
    }
  }

  private var panelWidth: CGFloat { 300 }
  /// The details along the bottom of a narrow column: at most this tall.
  private var dockHeight: CGFloat { max(160, min(300, height * 0.45)) }

  private func panel<V: View>(@ViewBuilder _ v: () -> V) -> some View {
    let content = v()
    // As tall as its content, at most the room it has: then it scrolls (a circle's 30 people never run off the page).
    return GraphPanel(padding: 14) {
      ViewThatFits(in: .vertical) {
        content.frame(maxWidth: .infinity, alignment: .leading)
        ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }
          .scrollBounceBehavior(.basedOnSize)
      }
    }
    .frame(width: wide ? panelWidth : nil)
    .frame(maxWidth: wide ? panelWidth : .infinity)
    .frame(maxHeight: wide ? min(460, height - 24 - (hasBar ? 52 : 0)) : dockHeight, alignment: wide ? .top : .bottom)
    .padding(.top, wide && hasBar ? 52 : 0)
  }
}

// MARK: details

/// A picked dot: who or what it is, why it is here, its strongest ties, and where to go from it.
struct NodeDetails: View {
  let answer: GraphAnswer
  let node: GraphNode
  let model: GraphsModel
  let pick: (GraphPick?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 10) {
        GraphDot(slot: node.group, kind: node.kind, size: 14).padding(.top, 3)
        VStack(alignment: .leading, spacing: 2) {
          Text(node.kind == .you ? String(localized: "You") : node.name).font(.headline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
          if let s = GraphText.subtitle(node, in: answer) { Text(s).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        Spacer(minLength: 0)
        Button { pick(nil) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary).help("Close")
      }
      facts
      buttons
      why
      ties
    }
  }

  /// Why it is here: its ties to the answer's subjects (him and them on the path, the person of a network), each with
  /// its evidence; or what puts it in its circles.
  @ViewBuilder private var why: some View {
    let ends = whyEnds
    if !node.evidence.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Text(answer.contexts ? String(localized: "Why in these circles") : String(localized: "Why it is here")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        GraphEvidenceList(evidence: node.evidence)
      }
    } else if !ends.isEmpty {
      ForEach(ends, id: \.0.id) { other, e in
        VStack(alignment: .leading, spacing: 6) {
          Text(other.kind == .you ? String(localized: "With you") : String(localized: "With \(other.name)"))
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          if e.evidence.isEmpty {
            ForEach(GraphText.evidence(e), id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
          } else {
            GraphEvidenceList(evidence: e.evidence)
          }
        }
      }
    }
  }

  /// The answer's subjects this node is tied to (him, them), with the tie.
  private var whyEnds: [(GraphNode, GraphEdge)] {
    let subjects = answer.nodes.filter { ($0.focus || $0.kind == .you) && $0.id != node.id }
    return subjects.compactMap { s in answer.edges.first { $0.touches(node.id) && $0.touches(s.id) }.map { (s, $0) } }
  }

  @ViewBuilder private var facts: some View {
    let lines = factLines
    if !lines.isEmpty {
      VStack(alignment: .leading, spacing: 3) {
        ForEach(lines, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
      }
    }
  }

  private var factLines: [String] {
    var out: [String] = []
    if let t = node.meta.ties, answer.view == "network" { out.append(String(localized: "Tied to \(t) of your people")) }
    if node.isBridge, let b = answer.bridges.first(where: { $0.id == node.id }) {
      let names = b.circles.compactMap { c in answer.groups.first { ($0.circle ?? $0.id) == c }?.label }
      out.append(String(localized: "Links \(b.circles.count) circles") + (names.isEmpty ? "" : ": " + names.prefix(4).joined(separator: ", ")))
    }
    if let d = node.detail, node.evidence.isEmpty, whyEnds.isEmpty, node.kind != .meeting { out.append(d) }
    if node.kind == .meeting, node.name != node.label { out.insert(node.name, at: 0) }
    return out
  }

  @ViewBuilder private var buttons: some View {
    let person = node.personId
    FlowRow(spacing: 6) {
      if let l = node.link {
        Button(node.kind == .meeting ? String(localized: "Open Meeting") : String(localized: "Open")) { Sections.follow(l) }
      }
      if let p = person, node.kind != .you {
        if !(answer.view == "person" && answer.subject?.id == p) {
          Button("Network") { model.showPerson(p, name: node.kind == .place ? nil : node.name) }
        }
        if !(answer.view == "path" && answer.subject?.id == p) {
          Button("How You Know Them") { model.showIntro(to: p, name: node.kind == .place ? nil : node.name) }
        }
      }
    }
    .controlSize(.small)
  }

  /// Its strongest ties in this graph: a click picks that one.
  @ViewBuilder private var ties: some View {
    let list = answer.edges(of: node.id).sorted { $0.weight > $1.weight }.prefix(6)
    if !list.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Text(node.kind == .meeting ? String(localized: "Named in it") : node.kind == .topic ? String(localized: "Meetings") : String(localized: "Strongest ties"))
          .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        ForEach(Array(list), id: \.id) { e in
          if let other = answer.node(e.other(node.id)) {
            Button { pick(.node(other.id)) } label: {
              HStack(spacing: 7) {
                GraphDot(slot: other.group, kind: other.kind, size: 8)
                Text(GraphText.tieName(other)).lineLimit(1)
                Spacer(minLength: 0)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(GraphText.evidence(e).joined(separator: "\n"))
          }
        }
      }
    }
  }
}

// feature: graphs.circles.names
/// The sheets a circle opens: his own name for it, and what it is made of.
enum CircleSheet: Identifiable, Hashable {
  case rename(String)
  case madeOf(String)
  var id: String { switch self { case .rename(let k): "rename:" + k; case .madeOf(let k): "made:" + k } }
}

/// A picked circle: its name (and the chat's own title under it), what it is, Rename and what it is made of, where it
/// comes from, and its people, most important first (feature: graphs.circles.names).
struct CircleDetails: View {
  let answer: GraphAnswer
  let group: GraphGroup
  let pick: (GraphPick?) -> Void
  var sheet: (CircleSheet) -> Void = { _ in }

  var body: some View {
    let id = group.circleId
    let byId = Dictionary(uniqueKeysWithValues: answer.nodes.map { ($0.id, $0) })
    let members: [GraphNode] = answer.ranked
      ? answer.members(of: id).compactMap { byId[$0] }
      : answer.nodes.filter { $0.kind != .you && ($0.meta.circles.contains(id) || $0.meta.circle == id) }
        .sorted { ($0.meta.circles.count > 1 ? 0 : 1, -$0.weight, $0.name) < ($1.meta.circles.count > 1 ? 0 : 1, -$1.weight, $1.name) }
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 10) {
        GraphDot(slot: group.color, size: 14).padding(.top, 3)
        VStack(alignment: .leading, spacing: 2) {
          Text(group.label).font(.headline).lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          if let t = GraphText.circleSubtitle(group) {
            Text(t).font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
          }
          Text(answer.ranked ? GraphText.circleAbout(group) : [GraphText.circleKind(group), group.size.map(GraphText.people)].compactMap { $0 }.joined(separator: " · "))
            .font(.callout).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Button { pick(nil) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary).help("Close")
      }
      FlowRow(spacing: 6) {
        if group.renamable, let key = group.key {
          Button("Rename…") { sheet(.rename(key)) }
        }
        if let key = group.key, answer.ranked {
          Button("What This Circle Is Made Of") { sheet(.madeOf(key)) }
        }
        if let l = group.link {
          Button(group.kind == "meetings" ? String(localized: "Open Meetings") : String(localized: "Open Chat")) { Sections.follow(l) }
        }
      }
      .controlSize(.small)
      if !group.evidence.isEmpty && !answer.ranked {
        VStack(alignment: .leading, spacing: 6) {
          Text("Where it comes from").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          GraphEvidenceList(evidence: group.evidence)
        }
      }
      if !members.isEmpty {
        VStack(alignment: .leading, spacing: 5) {
          Text("Who is in it").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          ForEach(members.prefix(30)) { n in
            Button { pick(.node(n.id)) } label: {
              HStack(alignment: .firstTextBaseline, spacing: 7) {
                GraphDot(slot: n.group, kind: n.kind, size: 8)
                VStack(alignment: .leading, spacing: 1) {
                  Text(n.name).lineLimit(1)
                  if answer.ranked {
                    let line = GraphText.memberLine(n, circle: id, in: answer)
                    if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                  }
                }
                Spacer(minLength: 0)
                if !answer.ranked, n.meta.circles.count > 1 {
                  Text(String(localized: "in \(n.meta.circles.count) circles")).font(.caption).foregroundStyle(.secondary)
                }
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
          if members.count > 30 { Text("and \(members.count - 30) more").font(.caption).foregroundStyle(.secondary) }
        }
      }
    }
  }
}

/// His own name for a circle (feature: graphs.circles.names): the gateway keeps it across changes of its people; an
/// empty name, or Use Suggested Name, gives it back the generated one.
struct CircleRenameSheet: View {
  let group: GraphGroup
  let model: GraphsModel
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @FocusState private var focused: Bool

  private var clean: String? { GraphCircleName.clean(name) }
  private var tooLong: Bool { (clean?.count ?? 0) > GraphCircleName.maxLength }
  private var busy: Bool { model.renaming == group.key }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Rename Circle").font(.headline)
      VStack(alignment: .leading, spacing: 6) {
        TextField("Name", text: $name, prompt: Text(group.generatedName ?? group.label))
          .textFieldStyle(.roundedBorder)
          .focused($focused)
          .onSubmit { save(clean) }
        Text(tooLong ? String(localized: "At most \(GraphCircleName.maxLength) characters.") : hint)
          .font(.caption).foregroundStyle(tooLong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).fixedSize(horizontal: false, vertical: true)
        if let e = model.renameError { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
      }
      HStack {
        if group.nameSource == "owner", group.generatedName != nil {
          Button("Use Suggested Name") { save(nil) }.disabled(busy)
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") { save(clean) }.keyboardShortcut(.defaultAction).disabled(busy || tooLong || clean == (group.nameSource == "owner" ? group.label : nil))
      }
    }
    .padding(20)
    .frame(width: 380)
    .onAppear { name = group.nameSource == "owner" ? group.label : ""; model.renameError = nil; focused = true }
  }

  private var hint: String {
    if let g = group.generatedName { return String(localized: "Leave it empty for the suggested name, «\(g)».") }
    return String(localized: "Leave it empty for its chat's name.")
  }

  private func save(_ n: String?) {
    guard let key = group.key else { return }
    Task { if await model.renameCircle(key: key, name: n) { dismiss() } }
  }
}

/// What a circle is made of (feature: graphs.circles.names): its name and where the name comes from, the chat or
/// workplace it grew from, the chats folded into it and why, its people's newest meetings, and the chats that are no
/// circle at all, with why.
struct CircleMadeOfSheet: View {
  let answer: GraphAnswer
  let group: GraphGroup
  @Environment(\.dismiss) private var dismiss
  @State private var droppedOpen = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          GraphDot(slot: group.color, size: 12)
          Text(group.label).font(.title3.weight(.semibold)).lineLimit(2)
        }
        if let s = GraphText.nameSource(group) { Text(s).font(.callout).foregroundStyle(.secondary) }
      }
      .padding(20)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          InspectorSection(String(localized: "Grew from")) {
            GraphCard(padding: 10) {
              VStack(alignment: .leading, spacing: 2) {
                Text(group.title.map { "«\($0)»" } ?? group.placeLabel ?? group.label).lineLimit(2).textSelection(.enabled)
                Text(GraphText.circleAbout(group)).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
          if !group.merged.isEmpty {
            InspectorSection(String(localized: "Also made of")) {
              GraphCard(padding: 10) {
                VStack(alignment: .leading, spacing: 7) {
                  ForEach(Array(group.merged.enumerated()), id: \.offset) { _, m in
                    VStack(alignment: .leading, spacing: 1) {
                      Text("«\(m.title)»").lineLimit(2).textSelection(.enabled)
                      Text([GraphText.mergedReason(m.reason), m.members.map(GraphText.people)].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    }
                  }
                }
              }
            }
          }
          if !group.meetings.isEmpty {
            InspectorSection(String(localized: "Its people's meetings")) {
              GraphCard(padding: 10) {
                VStack(alignment: .leading, spacing: 7) {
                  ForEach(group.meetings) { m in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                      VStack(alignment: .leading, spacing: 1) {
                        Text(m.title).lineLimit(2)
                        if !m.date.isEmpty { Text(GraphText.day(m.date)).font(.caption).foregroundStyle(.secondary) }
                      }
                      Spacer(minLength: 6)
                      if let l = m.link { Button("Open") { Sections.follow(l) }.controlSize(.small) }
                    }
                  }
                }
              }
            }
          }
          if !answer.dropped.isEmpty {
            InspectorSection(String(localized: "Not circles")) {
              DisclosureGroup(isExpanded: $droppedOpen) {
                GraphCard(padding: 10) {
                  VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(answer.dropped.enumerated()), id: \.offset) { _, d in
                      VStack(alignment: .leading, spacing: 1) {
                        Text("«\(d.title)»").lineLimit(2).textSelection(.enabled)
                        Text([GraphText.droppedReason(d.reason), d.members.map(GraphText.people)].compactMap { $0 }.joined(separator: " · "))
                          .font(.caption).foregroundStyle(.secondary)
                      }
                    }
                  }
                }
                .padding(.top, 6)
              } label: {
                Text(String(localized: "\(answer.dropped.count) chats left out, and why")).font(.callout).foregroundStyle(.secondary)
              }
            }
          }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      Divider()
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      .padding(14)
    }
    .frame(width: 440, height: 520)
  }
}

/// A picked tie: the two of them and what ties them.
struct EdgeDetails: View {
  let answer: GraphAnswer
  let edge: GraphEdge
  let model: GraphsModel
  let pick: (GraphPick?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 4) {
          end(edge.source)
          end(edge.target)
        }
        Spacer(minLength: 0)
        Button { pick(nil) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary).help("Close")
      }
      Text(GraphText.strength(edge.strong)).font(.caption.weight(.semibold)).foregroundStyle(edge.strong ? .primary : .secondary)
      if edge.evidence.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          ForEach(GraphText.evidence(edge), id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
      } else {
        GraphEvidenceList(evidence: edge.evidence)
      }
      FlowRow(spacing: 6) {
        ForEach([edge.source, edge.target], id: \.self) { id in
          if let n = answer.node(id), let p = n.personId, n.kind != .you, !(answer.view == "path" && answer.subject?.id == p) {
            Button(String(localized: "How You Know \(n.name)")) { model.showIntro(to: p, name: n.kind == .place ? nil : n.name) }
          }
        }
      }
      .controlSize(.small)
    }
  }

  @ViewBuilder private func end(_ id: String) -> some View {
    if let n = answer.node(id) {
      Button { pick(.node(id)) } label: {
        HStack(spacing: 7) {
          GraphDot(slot: n.group, kind: n.kind, size: 10)
          Text(n.kind == .you ? String(localized: "You") : n.name).font(.headline).lineLimit(2)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }
}

/// How you know them, in words beside the drawing: where you talk, who you both know (best first), or the chain.
struct PathSummary: View {
  let answer: GraphAnswer
  let model: GraphsModel
  /// Side by side (where you talk, who can introduce you, the chain), or one under the other.
  var columns = true
  let pick: (GraphPick?) -> Void
  @State private var mentionedOpen = false

  var body: some View {
    let layout = columns ? AnyLayout(HStackLayout(alignment: .top, spacing: 28)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
    layout { parts }
  }

  @ViewBuilder private var parts: some View {
    let s = answer.summary!
    Group {
      if let note = answer.note {
        Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      let strongDirect = s.directEvidence.filter(\.strong), weakDirect = s.directEvidence.filter { !$0.strong }
      if !strongDirect.isEmpty {
        InspectorSection(answer.sourceIsYou ? String(localized: "Where you talk") : String(localized: "Where they talk")) {
          // What only names the two of them is there too, folded under its own heading.
          GraphEvidenceList(evidence: s.directEvidence)
        }
      } else if !weakDirect.isEmpty {
        // No chat, group or meeting together: what is said about the two of them is all there is.
        InspectorSection(answer.sourceIsYou ? String(localized: "What is said about you two") : String(localized: "What is said about them")) {
          Text("No chat, small group or meeting together in your data.").font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          GraphEvidenceList(evidence: weakDirect, foldWeak: false)
        }
      } else if !s.places.isEmpty {
        InspectorSection("Where you talk") {
          ForEach(s.places, id: \.ns) { p in
            Button { pick(answer.node("ns:" + p.ns).map { .node($0.id) }) } label: {
              // The same mark as on the graph: the summary is the drawing's legend too.
              HStack(spacing: 8) {
                GraphDot(slot: answer.node("ns:" + p.ns)?.group ?? 2, kind: .place, size: 9)
                Image(systemName: icon(p.kind)).foregroundStyle(.secondary).frame(width: 18)
                Text(GraphText.place(p)).lineLimit(2)
              }
              .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
      if !s.mutual.isEmpty {
        InspectorSection(answer.sourceIsYou ? String(localized: "Ask for an intro") : String(localized: "Both know")) {
          ForEach(Array(s.mutual.prefix(8).enumerated()), id: \.element) { i, id in
            if let n = answer.node(id) {
              Button { pick(.node(id)) } label: {
                HStack(spacing: 8) {
                  GraphDot(slot: n.group, kind: n.kind, size: 9)
                  Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 14, alignment: .trailing)
                  Text(n.name).lineLimit(1)
                  Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .contextMenu {
                if let l = n.link { Button("Open") { Sections.follow(l) } }
                Button("Network") { model.showPerson(id, name: n.name) }
              }
            }
          }
          if s.mutualTotal > min(8, s.mutual.count) {
            Text("and \(s.mutualTotal - min(8, s.mutual.count)) more").font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      if let chain = s.chain, chain.count > 2 {
        InspectorSection("Through") {
          Text(chain.map { id in answer.node(id).map { $0.kind == .you ? String(localized: "You") : $0.name } ?? id }.joined(separator: " → "))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      if s.places.isEmpty && s.directEvidence.isEmpty && s.mutual.isEmpty && (s.chain?.count ?? 0) < 3 {
        Text(s.alsoMentioned.isEmpty ? String(localized: "Nothing ties you yet.") : String(localized: "No chat, group or meeting ties you yet."))
          .foregroundStyle(.secondary)
      }
      if s.mutual.isEmpty, (s.chain?.count ?? 0) < 3, !strongDirect.isEmpty || !weakDirect.isEmpty {
        InspectorSection(answer.sourceIsYou ? String(localized: "Ask for an intro") : String(localized: "Both know")) {
          Text("Nobody you talk to also talks to them.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      if !s.alsoMentioned.isEmpty {
        // Not contacts and not intros: people only named in the same meeting or fact as both of them. Folded.
        InspectorSection(String(localized: "Also named together")) {
          DisclosureGroup(isExpanded: $mentionedOpen) {
            VStack(alignment: .leading, spacing: 6) {
              ForEach(s.alsoMentioned.prefix(12)) { m in
                VStack(alignment: .leading, spacing: 2) {
                  HStack(spacing: 6) {
                    Text(m.name).lineLimit(1)
                    Spacer(minLength: 0)
                    if let l = m.link { Button("Open") { Sections.follow(l) }.controlSize(.mini) }
                  }
                  ForEach(Array(m.evidence.prefix(2).enumerated()), id: \.offset) { _, ev in
                    Text(GraphText.line(ev)).font(.caption).foregroundStyle(.secondary)
                    ForEach(ev.items.prefix(2)) { GraphEvidenceItem(item: $0) }
                  }
                }
              }
            }
            .padding(.top, 4)
          } label: {
            Text(String(localized: "\(s.alsoMentionedTotal) people named in the same meetings or facts, not contacts"))
              .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
    .frame(maxWidth: columns ? 380 : .infinity, alignment: .topLeading)
  }

  private func icon(_ kind: String) -> String {
    switch kind {
    case "chat": "bubble.left"
    case "email": "envelope"
    case "group": "person.3"
    case "meetings": "waveform"
    default: "square.dashed"
    }
  }
}

// MARK: problems

/// What went wrong, in the spec's words, with the way out where there is one.
struct GraphProblemView: View {
  let problem: GraphProblem
  let tab: GraphTab
  let model: GraphsModel

  var body: some View {
    switch problem {
    case .notSetUp:
      ContentUnavailableView("Graphs are not set up on this server", systemImage: "point.3.connected.trianglepath.dotted")
    case .notOwner:
      ContentUnavailableView("Only the owner can see this.", systemImage: "lock")
    case .unknownPerson:
      ContentUnavailableView("Not in your people", systemImage: "person.crop.circle.badge.questionmark",
                             description: Text("Search for them in the list on the left."))
    case .ambiguous(_, let candidates):
      VStack(spacing: 14) {
        ContentUnavailableView("Several people go by that name", systemImage: "person.2", description: Text("Which one?"))
          .fixedSize(horizontal: false, vertical: true)
        GraphCard {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(candidates) { c in
              Button { model.choose(c, for: tab) } label: {
                HStack {
                  VStack(alignment: .leading, spacing: 1) {
                    Text(c.name)
                    if let h = c.hint { Text(h).font(.caption).foregroundStyle(.secondary) }
                  }
                  Spacer()
                  Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .padding(.vertical, 6).contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              if c.id != candidates.last?.id { Divider() }
            }
          }
        }
        .frame(maxWidth: 360)
      }
      .padding(24)
    case .restarting:
      retry("The graph is restarting", "Try again in a few minutes.", "arrow.clockwise.circle")
    case .failed(let m):
      retry("Can't draw this graph", m, "exclamationmark.triangle")
    case .offline(let m):
      retry("Can't reach the server", m, "wifi.slash")
    case .other(let m):
      retry("Something went wrong", m, "exclamationmark.triangle")
    }
  }

  private func retry(_ title: LocalizedStringKey, _ detail: String, _ icon: String) -> some View {
    ContentUnavailableView {
      Label(title, systemImage: icon)
    } description: {
      Text(detail)
    } actions: {
      Button("Try Again") { Task { await model.load(tab, force: true) } }
    }
  }
}
