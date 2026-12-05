import SwiftUI
import SuslikKit
import SuslikUI

// feature: memory.page
/// The Memory page's parts, in its list column: picking one scrolls the page to it.
enum MemoryPart: String, CaseIterable, Identifiable, Hashable {
  case importing = "import", sources, health
  var id: String { rawValue }

  var title: String {
    switch self {
    case .importing: String(localized: "Memory import")
    case .sources: String(localized: "Sources")
    case .health: String(localized: "Data Health")
    }
  }

  var icon: String {
    switch self {
    case .importing: "square.and.arrow.down.on.square"
    case .sources: "tray.2"
    case .health: "stethoscope"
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

  /// Keeps data health fresh for the badge while the window is open: at once, then every five minutes (the gateway
  /// keeps its answer that long). The import and the connections follow on their own (MemoryImportFeed.follow).
  func followMemory() async {
    await graphs.checkAvailable()
    var round = 0
    while !Task.isCancelled {
      if graphs.available == true { await graphs.loadHealth(force: round > 0, issues: false) }
      round += 1
      try? await Task.sleep(for: .seconds(300))
    }
  }
}

/// Memory's list column: its parts, each with what it says now and a count where something needs a look (the counts
/// add up to the sidebar's badge), and the way to Settings ▸ Connections at its foot.
struct MemoryList: View {
  @Bindable var sections: Sections
  private var feed: MemoryImportFeed { .shared }

  var body: some View {
    let o = sections.memoryOverview
    let parts = MemoryList.parts(o, health: sections.graphs.available == true)
    List(selection: Binding<MemoryPart?>(get: { sections.memoryPart ?? parts.first }, set: { if let p = $0 { sections.memoryPart = p } })) {
      Section {
        ForEach(parts) { p in
          SectionListRow(title: p.title, summary: summary(p, o), icon: p.icon, count: MemoryList.count(p, o), probe: "memory list \(p.rawValue)")
            .tag(p)
        }
      }
    }
    .listStyle(.sidebar)
    .overlay { if parts.isEmpty { ContentUnavailableView("Nothing in memory yet", systemImage: "brain") } }
    .columnFooter(feed.connections == nil ? nil : ColumnFooterButton(
      title: String(localized: "Connections…"), icon: "link",
      help: String(localized: "Settings ▸ Connections: the accounts Suslik signs in to")) { MemoryPage.openConnections() })
  }

  static func parts(_ o: MemoryOverview, health: Bool) -> [MemoryPart] {
    MemoryPart.allCases.filter {
      switch $0 {
      case .importing: o.memoryImport != nil
      case .sources: !o.sources.isEmpty
      case .health: health
      }
    }
  }

  /// The part's share of the badge.
  static func count(_ p: MemoryPart, _ o: MemoryOverview) -> Int {
    o.attention.filter {
      switch ($0, p) {
      case (.paused, .importing), (.stalled, .importing), (.missingKey, .sources), (.signIn, .sources), (.stale, .health): true
      default: false
      }
    }.count
  }

  private func summary(_ p: MemoryPart, _ o: MemoryOverview) -> String {
    switch p {
    case .importing:
      return o.memoryImport.map(MemoryImportStatus.summary) ?? ""
    case .sources:
      if let s = o.sources.first(where: { $0.on && !$0.missingKeys.isEmpty }) {
        return String(localized: "\(s.connector?.title ?? MemoryImportText.name(s.id)) needs a key")
      }
      if let s = o.sources.first(where: { $0.connector?.needsSignin == true && $0.connector?.off != true }), let c = s.connector {
        return String(localized: "Sign in to \(c.title) again")
      }
      return String(localized: "\(o.sources.filter(\.inMemory).count) of \(o.sources.count) on")
    case .health:
      // Each source's own state (the badge counts the same): the first that needs a look, in its words.
      if let list = feed.sources { return HealthWords.lookSummary(list.sources, importState: feed.status?.state) }
      guard let h = sections.graphs.health.value else { return String(localized: "What is off in your data") }
      // What the badge counts (a source turned on), and named as what lags: memory, when the backup has newer data
      // than memory, or the backup itself (HealthWords.memoryBehind). "Telegram is behind" read as either.
      let first = o.attention.lazy.compactMap { a -> GraphHealth.Source? in
        if case .stale(let id) = a { return h.sources.first { $0.id == id } } else { return nil }
      }.first
      guard let s = first else { return String(localized: "Backups up to date") }
      return GraphText.behind(s, setup: feed.sources?.source(for: s, catalog: h.catalog))
    }
  }
}

/// The Memory page: the import's progress, backlog, cap and pauses (MemoryImportStatus), each source with its opt-in,
/// data health per source, and the way to Settings ▸ Connections, where the sign-ins stay.
struct MemoryPage: View {
  static let spacing: CGFloat = 18
  @Bindable var sections: Sections
  /// Your Cap…'s sheet, while it is open.
  @State private var capEditor: MemoryCapEditor?
  /// The page's height: a source's sheet fits in the window (feature: memory.sources).
  @State private var viewport: CGFloat = 700
  /// The import reads live while the page is open and the app is not in the background.
  @Environment(\.scenePhase) private var phase
  private var feed: MemoryImportFeed { .shared }
  private var graphs: GraphsModel { sections.graphs }

  static func editor(_ cap: MemoryCap, backend: Backend) -> MemoryCapEditor {
    MemoryCapEditor(cap: cap) { [backend] a in try await backend.setMemoryImportCap(a) }
  }

  var body: some View {
    let o = sections.memoryOverview
    ScrollViewReader { proxy in
      DetailScroll {
        VStack(alignment: .leading, spacing: Self.spacing) {
          if let m = o.memoryImport {
            InspectorSection("Memory import") {
              GraphCard(padding: 12) {
                // The cap, changed on its own line where its effect shows (feature: memory.page); read-only where the
                // server cannot write it (501) or for another account.
                MemoryImportStatus(status: m, changeCap: feed.cap.map { cap in { capEditor = Self.editor(cap, backend: sections.backend) } })
              }
            }
              .id(MemoryPart.importing)
          }
          if !o.sources.isEmpty {
            InspectorSection("Sources") {
              MemorySources(sources: o.sources, backend: sections.backend, connections: feed.connections != nil) {
                Task { await feed.refresh(sections.backend) }
              }
              .environment(\.openConnections) { MemoryPage.openConnections() }
            }
            .id(MemoryPart.sources)
          }
          if graphs.available == true { DataHealthSection(sections: sections, setup: feed.sources, cache: feed.sourceCache,
                                                               sheetHeight: min(640, max(240, viewport - 110))) }
        }
        .padding([.horizontal, .bottom], 20)
        .frame(maxWidth: 980, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      // The top padding as a content margin: a part picked in the list lands as the page's top sits at rest, below the
      // toolbar band's fade, not in it ("DATA HEALTH" came out faint, scrolled to the band's edge).
      .contentMargins(.top, 20, for: .scrollContent)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
      .onChange(of: sections.memoryPart, initial: true) { _, p in
        guard let p else { return }
        // After this frame: a part the deep link names may only now be laid out.
        DispatchQueue.main.async { withAnimation { proxy.scrollTo(p, anchor: .top) } }
      }
      .onReceive(NotificationCenter.default.publisher(for: .suslikShow)) { n in
        // "memory-issues:<kind>" (the demo captures): that kind of data problem at the top, as he would scroll to it.
        guard let t = n.object as? String, t.hasPrefix("memory-issues:") else { return }
        withAnimation { proxy.scrollTo("issues:" + t.dropFirst(14), anchor: .top) }
      }
    }
    .overlay {
      if o.memoryImport == nil && o.sources.isEmpty && graphs.available != true {
        ContentUnavailableView {
          Label("Nothing in memory yet", systemImage: "brain")
        } description: {
          Text("Connect your accounts: what Suslik imports from them, and how fresh it is, shows here.")
        } actions: {
          if feed.connections != nil { Button("Open Connections…") { Self.openConnections() } }
        }
      }
    }
    .sheet(item: Binding(get: { capEditor.map(CapSheetID.init) }, set: { if $0 == nil { capEditor = nil } })) { id in
      MemoryCapSheet(editor: id.editor, saved: { Task { await feed.refresh(sections.backend) } }) { capEditor = nil }
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikShow)) { n in
      // "memory-cap[:share:<0.35>|:usd:<40>:<day|month>]" (the demo captures): Your Cap… as a click opens it, and the
      // value picked as he would pick it.
      guard let t = n.object as? String else { return }
      if t == "dismiss" { capEditor = nil }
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
      if graphs.available == true { await graphs.loadHealth() }
      await status
    }
    .task(id: phase == .background) {
      guard phase != .background else { return }
      await feed.watch(sections.backend)
    }
  }

  /// Settings ▸ Connections: the accounts' sign-ins live there, not here.
  static func openConnections() { SettingsRouter.shared.open(page: "connections") }
}

/// The cap's sheet as an identifiable item (one editor per opening).
private struct CapSheetID: Identifiable {
  let editor: MemoryCapEditor
  var id: ObjectIdentifier { ObjectIdentifier(editor) }
}
