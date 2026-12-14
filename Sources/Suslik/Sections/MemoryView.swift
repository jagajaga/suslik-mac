import SwiftUI
import SuslikKit
import SuslikUI

// feature: memory.page
/// The Memory page's parts, in its list column: the page itself, each kind of problem to review, and Details.
enum MemoryPart: Hashable, Identifiable {
  case overview, details
  case review(String)
  /// Memory ▸ Contours and its screens (feature: contours.review): the shared ContoursPlace.
  case contours(ContourRoute)

  var id: String { rawValue }

  /// "overview", "details", "review-<kind>": a link's part (memory:<part>). The old parts (import, sources, health)
  /// are the page itself now.
  init?(rawValue: String) {
    switch rawValue {
    case "overview", "import", "sources", "health": self = .overview
    case "details": self = .details
    default:
      if let r = ContourRoute(rawValue: rawValue) { self = .contours(r); return }
      guard rawValue.hasPrefix("review-"), case let k = String(rawValue.dropFirst(7)), MemoryHome.reviewKinds.contains(k) else { return nil }
      self = .review(k)
    }
  }

  var rawValue: String {
    switch self {
    case .overview: "overview"
    case .details: "details"
    case .review(let k): "review-\(k)"
    case .contours(let r): r.rawValue
    }
  }

  var title: String {
    switch self {
    case .overview: String(localized: "Memory")
    case .details: MemoryHome.detailsTitle
    case .review(let k): MemoryHome.reviewTitle(k)
    case .contours: ""
    }
  }

  var icon: String {
    switch self {
    case .overview: "brain"
    case .details: "chart.bar"
    case .review(let k): MemoryRow.needSymbol(k)
    case .contours(.statements): "text.quote"
    case .contours: "square.stack.3d.up"
    }
  }

  /// The list's row it is under: Contours for every screen of it but the statements, which have their own.
  var listed: MemoryPart {
    switch self {
    case .contours(.statements): .contours(.statements)
    case .contours: .contours(.page)
    default: self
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
      if graphs.available == true { await graphs.loadHealth(force: round > 0, issues: true) }
      round += 1
      try? await Task.sleep(for: .seconds(300))
    }
  }
}

/// Memory's list column: the page, a row for each kind of problem he has to answer (with its count), and Details.
struct MemoryList: View {
  @Bindable var sections: Sections
  private var feed: MemoryImportFeed { .shared }
  private var contours: ContoursModel { sections.store.contours }

  var body: some View {
    let needs = sections.memoryNeeds
    let parts = MemoryList.parts(needs, contours: contours.shown)
    List(selection: Binding<MemoryPart?>(get: { (sections.memoryPart ?? .overview).listed }, set: { if let p = $0, p != sections.memoryPart?.listed { sections.pick(p) } })) {
      Section {
        ForEach(parts) { p in
          SectionListRow(title: title(p), summary: summary(p, needs), icon: p.icon, count: MemoryList.count(p, needs), probe: "memory list \(p.rawValue)")
            .tag(p)
        }
      }
    }
    // Whether the server has contours (a server without circles answers 404: no row). feature: contours.review
    .task { await contours.loadIfNeeded() }
    .listStyle(.sidebar)
    .columnFooter(feed.connections == nil ? nil : ColumnFooterButton(
      title: String(localized: "Connections…"), icon: "link",
      help: String(localized: "Settings ▸ Connections: the accounts Suslik signs in to")) { MemoryPage.openConnections() })
  }

  static func parts(_ needs: [MemoryHome.Need], contours: ContoursPage? = nil) -> [MemoryPart] {
    // Contours and its statements, where the server has them (their titles are the server's).
    let c: [MemoryPart] = contours.map { p in
      p.title.isEmpty ? [] : [.contours(.page)] + (p.link("statements") == nil ? [] : [.contours(.statements)])
    } ?? []
    return [.overview] + needs.filter(\.isReview).map { .review($0.kind) } + c + [.details]
  }

  private func title(_ p: MemoryPart) -> String {
    switch p {
    case .contours(.statements): contours.shown?.link("statements")?.title ?? ""
    case .contours: contours.shown?.title ?? ""
    default: p.title
    }
  }

  /// A review part's count of problems; the page's own, the sources that need him.
  static func count(_ p: MemoryPart, _ needs: [MemoryHome.Need]) -> Int {
    switch p {
    case .overview: needs.filter { !$0.isReview }.count
    case .review(let k): needs.first { $0.kind == k }?.count ?? 0
    case .details, .contours: 0
    }
  }

  private func summary(_ p: MemoryPart, _ needs: [MemoryHome.Need]) -> String {
    switch p {
    case .overview: MemoryHome.status(feed.status, setup: feed.sources).title
    case .review(let k): needs.first { $0.kind == k }?.title ?? ""
    case .details: MemoryHome.detailsHint
    case .contours(.statements): contours.shown?.link("statements")?.line ?? ""
    case .contours: contours.shown.map(ContoursHome.entryDetail) ?? ""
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
    DetailScroll {
      VStack(alignment: .leading, spacing: Self.spacing) {
        switch part {
        case .overview: overview
        case .details: details
        case .review:
          if let review { MemoryReviewView(model: review, ask: { p in Task { await graphs.ask(p) } }, follow: { Sections.follow($0) }) }
          else { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
        case .contours(let r):
          // feature: contours.review, contours.edit, contours.floors, contours.quote, statements.edit
          // Each screen of Contours in the detail column, Back to the one it was opened from.
          if !sections.contourBack.isEmpty {
            Button { sections.contourGoBack() } label: { Label("Back", systemImage: "chevron.left") }
              .buttonStyle(.borderless)
              .keyboardShortcut("[", modifiers: .command)
          }
          ContoursPlace(model: sections.store.contours, route: r, open: { sections.open(.contours($0)) }, back: { sections.contourGoBack() })
            .id(r)
        }
      }
      .padding([.horizontal, .bottom], 20)
      .frame(maxWidth: 820, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .contentMargins(.top, 20, for: .scrollContent)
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
      if graphs.available == true { await graphs.loadHealth(issues: true) }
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
      MemoryHomeTop(status: status, knows: MemoryHome.knows(graphs.health.value, setup: feed.sources), openStatus: {
        if status.opens == .cap, let cap = feed.cap { capEditor = Self.editor(cap, backend: sections.backend) }
        else { sections.memoryPart = .details }
      }, ask: { asking = true })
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
      // Contours, where the server has them (feature: contours.review).
      ContoursEntry(model: sections.store.contours) { sections.open(.contours($0)) }
      MemoryDetailsRow { sections.memoryPart = .details }
    }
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
