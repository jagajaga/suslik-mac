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
  var memoryOverview: MemoryOverview {
    let feed = MemoryImportFeed.shared
    return MemoryOverview(memoryImport: feed.status, connections: feed.connections,
                          health: graphs.available == true ? graphs.health.value : nil)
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
      case (.paused, .importing), (.missingKey, .sources), (.stale, .health): true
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
        return String(localized: "\(MemoryImportText.name(s.id)) needs a key")
      }
      return String(localized: "\(o.sources.filter(\.inMemory).count) of \(o.sources.count) on")
    case .health:
      guard let h = sections.graphs.health.value else { return String(localized: "What is off in your data") }
      // What the badge counts (a source turned on), and named as what it is: the source's backup, not the import into
      // memory ("Telegram is behind" read as the import while the Sources row said Telegram was not imported).
      let first = o.attention.lazy.compactMap { a -> GraphHealth.Source? in
        if case .stale(let id) = a { return h.sources.first { $0.id == id } } else { return nil }
      }.first
      guard let s = first else { return String(localized: "Backups up to date") }
      return GraphText.backupBehind(s)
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
            }
            .id(MemoryPart.sources)
          }
          if graphs.available == true { DataHealthSection(sections: sections) }
        }
        .padding([.horizontal, .bottom], 20)
        .frame(maxWidth: 980, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      // The top padding as a content margin: a part picked in the list lands as the page's top sits at rest, below the
      // toolbar band's fade, not in it ("DATA HEALTH" came out faint, scrolled to the band's edge).
      .contentMargins(.top, 20, for: .scrollContent)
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
      await feed.refresh(sections.backend)
      if graphs.available == true { await graphs.loadHealth() }
    }
  }

  /// Settings ▸ Connections: the accounts' sign-ins live there, not here.
  static func openConnections() { SettingsRouter.shared.open(page: "connections") }
}

/// The sources of his memory, a row each (MemorySourceRow), in one card: Telegram's and WhatsApp's history while it is
/// off offers Import… (Import My History on that source); under them, the way to Settings ▸ Connections for the
/// accounts' sign-ins (a link, not a copy of its rows). Its words are measured in the captures (TextContrast).
struct MemorySources: View {
  let sources: [MemoryOverview.Source]
  let backend: SectionsBackend
  /// Settings ▸ Connections is there (the owner's, on a server with it).
  var connections = true
  /// After Import My History closed: read the state again.
  var refresh: () -> Void = {}
  @State private var open: HistorySource?
  @State private var model: ConnectionsModel?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      GraphCard(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(sources) { s in
            if s.id != sources.first?.id { Divider().padding(.leading, 40) }
            MemorySourceRow(source: s) {
              guard let h = s.history else { return }
              model = ConnectionsModel(backend: backend)
              open = h
            }
          }
        }
      }
      if sources.contains(where: \.optIn) {
        Text("Nothing is imported from a source that is off, or spent on it. Your cap applies once you turn it on.")
          .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("memory opt-in note")
      }
      if connections {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text("Accounts and their sign-ins are in Settings ▸ Connections.")
            .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("memory connections text")
          Spacer(minLength: 8)
          Button("Open Connections…") { MemoryPage.openConnections() }
        }
      }
    }
    .sheet(item: $open, onDismiss: { model = nil; refresh() }) { s in
      if let model { HistoryImportSheet(model: model, only: s) { open = nil } }
    }
  }
}

/// One source: its symbol and name, its state (the history's for Telegram and WhatsApp, as Import My History says it;
/// the connection's for the rest, as Settings ▸ Connections says it), its part of the import, and a key it lacks.
struct MemorySourceRow: View {
  let source: MemoryOverview.Source
  let importHistory: () -> Void

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: ConnectionRow.symbol(source.connection?.id ?? source.id)).foregroundStyle(.secondary).frame(width: 18)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(MemoryImportText.name(source.id)).lineLimit(1).contrastProbe(probe("name"))
          badge
          Spacer(minLength: 8)
          if source.optIn { Button("Import…", action: importHistory) }
        }
        if let p = source.progress, p.total > 0 {
          Text(p.done >= p.total ? String(localized: "\(p.total) conversation-days imported") : String(localized: "\(p.done) of \(p.total) conversation-days"))
            .font(.caption).monospacedDigit().foregroundStyle(SecretsBadge.quietText).contrastProbe(probe("progress"))
        }
        if source.on, !source.missingKeys.isEmpty {
          Text("Needs the \(source.missingKeys.map(\.label).formatted(.list(type: .and)))")
            .font(.caption).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true).contrastProbe(probe("key"))
        }
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
  }

  @ViewBuilder private var badge: some View {
    if source.history != nil {
      HistoryBadge(history: source.connection?.history, probe: probe("badge"))
    } else if let c = source.connection {
      let b = ConnectionRow.badge(c)
      SecretsBadge(text: b.text, tone: b.tone, probe: probe("badge"))
    } else if source.progress != nil {
      let b = HistoryBadge.badge(Connection.History(state: .importing))
      SecretsBadge(text: b.text, tone: b.tone, probe: probe("badge"))
    }
  }

  /// Its words' names in a capture's contrast log (TextContrast; nothing is recorded outside the captures).
  private func probe(_ what: String) -> String { "memory \(source.id) \(what)" }
}

/// The cap's sheet as an identifiable item (one editor per opening).
private struct CapSheetID: Identifiable {
  let editor: MemoryCapEditor
  var id: ObjectIdentifier { ObjectIdentifier(editor) }
}
