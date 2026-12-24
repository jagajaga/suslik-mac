import SwiftUI
import SuslikKit
import SuslikUI

// feature: memory.page
/// The Memory page's parts, in its list column: the page itself, what Suslik knows, each kind of problem to review, and
/// Details. A subject of what it knows and one card open from there, under the same row.
enum MemoryPart: Hashable, Identifiable {
  case overview, details, cards
  case review(String)
  case subject(String)
  case card(String)

  var id: String { rawValue }

  /// "overview", "details", "cards", "cards-<subject>", "card-<id>", "review-<kind>": a link's part (memory:<part>). The old parts (import, sources, health)
  /// are the page itself now.
  init?(rawValue: String) {
    switch rawValue {
    case "overview", "import", "sources", "health": self = .overview
    case "details": self = .details
    case "cards": self = .cards
    case let s where s.hasPrefix("cards-"): self = .subject(String(s.dropFirst(6)))
    case let s where s.hasPrefix("card-"): self = .card(String(s.dropFirst(5)))
    default:
      guard rawValue.hasPrefix("review-"), case let k = String(rawValue.dropFirst(7)), MemoryHome.reviewKinds.contains(k) else { return nil }
      self = .review(k)
    }
  }

  var rawValue: String {
    switch self {
    case .overview: "overview"
    case .details: "details"
    case .cards: "cards"
    case .subject(let s): "cards-\(s)"
    case .card(let c): "card-\(c)"
    case .review(let k): "review-\(k)"
    }
  }

  /// The list's row it is under.
  var row: MemoryPart {
    switch self {
    case .subject, .card: .cards
    default: self
    }
  }

  var title: String {
    switch self {
    case .overview: String(localized: "Memory")
    case .cards, .subject, .card: MemoryCards.title
    case .details: MemoryHome.detailsTitle
    case .review(let k): MemoryHome.reviewTitle(k)
    }
  }

  var icon: String {
    switch self {
    case .overview: "brain"
    case .cards, .subject, .card: "square.stack"
    case .details: "chart.bar"
    case .review(let k): MemoryRow.needSymbol(k)
    }
  }
}

extension Sections {
  /// The Memory page and its sidebar badge, from the answers the app keeps: the import and the connections
  /// (MemoryImportFeed, every minute) and data health (GraphsModel), the last only where Graphs are on (the owner's).
  var memoryOverview: MemoryOverview { memoryOverview(feed: .shared) }

  /// The overview from [feed]'s import and connections (a test reads one of its own: every window follows the shared one).
  func memoryOverview(feed: MemoryImportFeed) -> MemoryOverview {
    MemoryOverview(memoryImport: feed.status, connections: feed.connections,
                   health: graphs.available == true ? graphs.health.value : nil, setup: feed.sources)
  }

  /// What needs him (MemoryHome.needs): the sources' problems and the kinds of problem to review.
  var memoryNeeds: [MemoryHome.Need] {
    MemoryHome.needs(memoryOverview, setup: MemoryImportFeed.shared.sources, issues: graphs.available == true ? graphs.issues.value : nil)
  }

  /// Keeps data health and its problems fresh while the window is open: at once, then every five minutes (the gateway
  /// keeps its answer that long). The import and the connections follow on their own (MemoryImportFeed.follow).
  func followMemory() async {
    await graphs.checkAvailable()
    var round = 0
    while !Task.isCancelled {
      if graphs.available == true {
        let again = round > 0
        async let cards: Void = graphs.loadCards(force: again)
        await graphs.loadHealth(force: again, issues: true)
        await cards
      }
      round += 1
      try? await Task.sleep(for: .seconds(300))
    }
  }
}

/// Memory's list column: the page, what Suslik knows (where the server has cards), a row for each kind of problem he has to answer (with its count), and Details.
struct MemoryList: View {
  @Bindable var sections: Sections
  private var feed: MemoryImportFeed { .shared }

  var body: some View {
    let needs = sections.memoryNeeds
    let parts = MemoryList.parts(needs, cards: sections.graphs.cards.value)
    List(selection: Binding<MemoryPart?>(get: { (sections.memoryPart ?? .overview).row }, set: { if let p = $0 { sections.memoryPart = p } })) {
      Section {
        ForEach(parts) { p in
          SectionListRow(title: p.title, summary: summary(p, needs), icon: p.icon, count: MemoryList.count(p, needs), probe: "memory list \(p.rawValue)")
            .tag(p)
        }
      }
    }
    .listStyle(.sidebar)
    .columnFooter(feed.connections == nil ? nil : ColumnFooterButton(
      title: String(localized: "Connections…"), icon: "link",
      help: String(localized: "Settings ▸ Connections: the accounts Suslik signs in to")) { MemoryPage.openConnections() })
  }

  static func parts(_ needs: [MemoryHome.Need], cards: MemoryCards? = nil) -> [MemoryPart] {
    [.overview] + (cards?.summary == nil ? [] : [.cards]) + needs.filter(\.isReview).map { .review($0.kind) } + [.details]
  }

  /// A review part's count of problems; the page's own, the sources that need him.
  static func count(_ p: MemoryPart, _ needs: [MemoryHome.Need]) -> Int {
    switch p {
    case .overview: needs.filter { !$0.isReview }.count
    case .review(let k): needs.first { $0.kind == k }?.count ?? 0
    case .cards, .subject, .card, .details: 0
    }
  }

  private func summary(_ p: MemoryPart, _ needs: [MemoryHome.Need]) -> String {
    switch p {
    case .overview: MemoryHome.status(feed.status, setup: feed.sources).title
    case .review(let k): needs.first { $0.kind == k }?.title ?? ""
    case .cards, .subject, .card: sections.graphs.cards.value?.summary ?? ""
    case .details: MemoryHome.detailsHint
    }
  }
}

/// The Memory page: the part picked in its list. The page itself answers three questions at its top (is memory working,
/// what does it know, does anything need me), then lists each source once and offers Details; a review part is one kind
/// of problem with its answers; Details is how memory is filled, the AI limit and the few numbers worth knowing.
struct MemoryPage: View {
  static let spacing: CGFloat = MemorySourceSheet.spacing
  @Bindable var sections: Sections
  /// Your Cap…'s sheet, while it is open.
  @State private var capEditor: MemoryCapEditor?
  /// A source's setup sheet (feature: memory.sources), while it is open.
  @State private var sheet: SourceSheetID?
  @State private var asking = false
  /// The page's height: a source's sheet fits in the window.
  @State private var viewport: CGFloat = 700
  /// What the cards of the subject on screen are searched for. feature: memory.cards
  @State private var search = ""
  /// The review part on screen (one kind of problem), made when it is picked.
  @State private var review: MemoryReviewModel?
  /// The import reads live while the page is open and the app is not in the background.
  @Environment(\.scenePhase) private var phase
  private var feed: MemoryImportFeed { .shared }
  private var graphs: GraphsModel { sections.graphs }

  static func editor(_ cap: MemoryCap, backend: Backend) -> MemoryCapEditor {
    MemoryCapEditor(cap: cap) { [backend] a in try await backend.setMemoryImportCap(a) }
  }

  var body: some View {
    let part = sections.memoryPart ?? .overview
    ScrollViewReader { proxy in page(part, proxy) }
  }

  private func page(_ part: MemoryPart, _ proxy: ScrollViewProxy) -> some View {
    DetailScroll {
      VStack(alignment: .leading, spacing: Self.spacing) {
        switch part {
        case .overview: overview
        case .details: details
        case .cards, .subject, .card: cards(part)
        case .review:
          if let review { MemoryReviewView(model: review, ask: { p in Task { await graphs.ask(p) } }, follow: { Sections.follow($0) }) }
          else { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
        }
      }
      .padding([.horizontal, .bottom], 20)
      .frame(maxWidth: 820, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .contentMargins(.top, 20, for: .scrollContent)
    // Each part from its top; back from a card, its subject where he left it.
    .id(part)
    .onChange(of: part) { old, new in
      if case .card(let id) = old, case .subject = new { Task { proxy.scrollTo(id, anchor: .center) } }
      if new.row != .cards || new == .cards { search = "" }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
    .task(id: part) {
      guard case .review(let k) = part, review?.kind != k else { return }
      let m = MemoryReviewModel(kind: k, backend: sections.backend)
      review = m
      await m.load()
    }
    .onChange(of: review?.pending.count) { _, _ in
      // an answer the server took: the page's counts follow
      Task { await graphs.loadHealth(force: true, issues: true) }
    }
    .sheet(item: Binding(get: { capEditor.map(CapSheetID.init) }, set: { if $0 == nil { capEditor = nil } })) { id in
      MemoryCapSheet(editor: id.editor, saved: { Task { await feed.refresh(sections.backend) } }) { capEditor = nil }
    }
    .sheet(item: $sheet) { item in
      MemorySourceSheet(editor: item.editor, upload: upload, maxHeight: min(640, max(240, viewport - 110)),
                        openConnection: { SettingsRouter.shared.openConnection($0) }) { sheet = nil }
    }
    .sheet(isPresented: $asking) {
      MemoryAskPrompt(send: { prompt in asking = false; Task { await graphs.ask(prompt) } }, cancel: { asking = false })
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikShow)) { n in
      // The demo captures: "memory-cap[:share:<0.35>|:usd:<40>:<day|month>]" (Your Cap… as a click opens it, and the
      // value picked as he would pick it), "memory-source:<id>" (a source's sheet), "memory-ask", "dismiss".
      guard let t = n.object as? String else { return }
      if t == "dismiss" { capEditor = nil; sheet = nil; asking = false }
      if t == "memory-ask" { asking = true }
      if t.hasPrefix("memory-source:"), let s = feed.sources?[String(t.dropFirst("memory-source:".count))] { open(s) }
      guard t.hasPrefix("memory-cap"), let cap = feed.cap else { return }
      let e = Self.editor(cap, backend: sections.backend)
      let p = t.split(separator: ":").map(String.init)
      if p.count == 3, p[1] == "share", let v = Double(p[2]) {
        if cap.shares.contains(v) { e.pick(v) } else { e.pickCustom(); e.text = String(Int((v * 100).rounded())) }
      } else if p.count == 4, p[1] == "usd", let period = MemoryImport.Period(rawValue: p[3]) {
        e.text = p[2]
        if period != e.period { e.pick(period) }
      }
      capEditor = e
    }
    .task {
      // Both at once: data health does not wait for the import's status (offline it waited out its time limit first).
      // feature: offline.cache
      async let status: Void = feed.refresh(sections.backend)
      if graphs.available == true {
        async let cards: Void = graphs.loadCards()
        await graphs.loadHealth(issues: true)
        await cards
      }
      await status
    }
    .task(id: phase == .background) {
      guard phase != .background else { return }
      await feed.watch(sections.backend)
    }
  }

  // MARK: the page

  @ViewBuilder private var overview: some View {
    let o = sections.memoryOverview
    let status = MemoryHome.status(feed.status, setup: feed.sources)
    if o.memoryImport == nil && o.sources.isEmpty && graphs.available != true && feed.status == nil {
      ContentUnavailableView {
        Label("Nothing in memory yet", systemImage: "brain")
      } description: {
        Text("Connect your accounts: what Suslik imports from them, and how fresh it is, shows here.")
      } actions: {
        if feed.connections != nil { Button("Open Connections…") { Self.openConnections() } }
      }
    } else {
      MemoryHomeTop(status: status, knows: MemoryHome.knows(graphs.health.value, setup: feed.sources, cards: graphs.cards.value), openStatus: {
        if status.opens == .cap, let cap = feed.cap { capEditor = Self.editor(cap, backend: sections.backend) }
        else { sections.memoryPart = .details }
      }, openCards: { sections.memoryPart = .cards }, ask: { asking = true })
      VStack(alignment: .leading, spacing: 10) {
        MemoryHeading(MemoryHome.needsHeader)
        MemoryNeeds(sections.memoryNeeds) { n in
          if n.isReview { sections.memoryPart = .review(n.kind) }
          else if let id = n.source, let s = feed.sources?[id] { open(s) }
          else { Self.openConnections() }
        }
      }
      if !o.sources.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          MemoryHeading(MemoryHome.sourcesHeader)
          MemorySources(sources: o.sources, backend: sections.backend, connections: feed.connections != nil, refresh: {
            Task { await feed.refresh(sections.backend) }
          }, openSource: feed.sources == nil ? nil : { id in if let s = feed.sources?[id] { open(s) } })
          .environment(\.openConnections) { MemoryPage.openConnections() }
        }
      }
      MemoryDetailsRow { sections.memoryPart = .details }
    }
  }

  // MARK: what Suslik knows

  // feature: memory.cards
  /// The subjects, one subject's cards, or one card. One that is gone since shows what it was in.
  @ViewBuilder private func cards(_ part: MemoryPart) -> some View {
    let all = graphs.cards.value
    if case .card(let id) = part, let (s, c) = all?.find(card: id) {
      back(to: .subject(s.id))
      MemoryCardView(card: c, follow: { Sections.follow($0) })
    } else if case .subject(let id) = part, let s = all?.subject(id) {
      back(to: .cards)
      MemoryHeading(s.title)
      SearchField(text: $search, prompt: String(localized: "Search cards")).frame(maxWidth: 320)
      MemorySubjectView(subject: s, search: search) { sections.memoryPart = .card($0.id) }
    } else {
      MemoryHeading(MemoryCards.title)
      MemorySubjectsView(cards: all, problem: graphs.cards.problem?.words) { sections.memoryPart = .subject($0.id) }
    }
  }

  private func back(to part: MemoryPart) -> some View {
    Button { sections.memoryPart = part } label: { Label("Back", systemImage: "chevron.left") }
      .buttonStyle(.borderless)
      .keyboardShortcut("[", modifiers: .command)
  }

  // MARK: Details

  @ViewBuilder private var details: some View {
    if let m = feed.shown {
      VStack(alignment: .leading, spacing: 10) {
        MemoryHeading(MemoryHome.howTitle)
        GraphCard(padding: 12) {
          // The cap, changed on its own line where its effect shows; read-only where the server cannot write it.
          MemoryImportStatus(status: m, changeCap: feed.cap.map { cap in { capEditor = Self.editor(cap, backend: sections.backend) } })
        }
      }
    }
    MemoryNumbers(MemoryHome.details(graphs.health.value))
    ForEach(graphs.health.value?.shownWarnings ?? [], id: \.text) { w in
      Label { Text(w.text).fixedSize(horizontal: false, vertical: true) } icon: {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      }
      .font(.callout)
    }
  }

  // MARK: helpers

  private func open(_ s: MemorySource) {
    sheet = SourceSheetID(editor: MemorySourceEditor(source: s, backend: sections.backend, cache: feed.sourceCache))
  }

  private var upload: (URL) async throws -> Void {
    let backend = sections.backend
    return { url in _ = try await backend.upload(fileURL: url, mimeType: "application/json") }
  }

  /// Settings ▸ Connections: the accounts' sign-ins live there, not here.
  static func openConnections() { SettingsRouter.shared.open(page: "connections") }
}

/// The cap's sheet as an identifiable item (one editor per opening).
private struct CapSheetID: Identifiable {
  let editor: MemoryCapEditor
  var id: ObjectIdentifier { ObjectIdentifier(editor) }
}

/// A source's sheet as an identifiable item (one editor per opening).
struct SourceSheetID: Identifiable {
  let editor: MemorySourceEditor
  var id: ObjectIdentifier { ObjectIdentifier(editor) }
}
