import SwiftUI
import SuslikKit

// feature: graphs.debug, memory.page
/// One source of the graph: its freshness, its newest data and last backup, its counts.
public struct SourceCard: View {
  public let source: GraphHealth.Source
  /// Its source's memory state (feature: memory.sources), over the graph's own word; nil when the sources list does
  /// not have it (the phone, an older server).
  public var feed: MemorySource.FeedState.Feed?
  /// Under the pointer, opening its setup.
  public var lit = false

  public var body: some View {
    GraphCard(padding: 12, lit: lit) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
          Text(HealthWords.source(source.id, label: source.label)).font(.headline).lineLimit(1).contrastProbe("health \(source.id) name")
          Spacer(minLength: 4)
          status
        }
        if let n = source.newest {
          line(String(localized: "Newest data"), when(n, days: source.dataAgeDays))
        }
        if let w = source.lastWrite {
          // When something of it last went into memory (the graph's own last write).
          line(String(localized: "Last added"), when(w, days: source.ageDays))
        }
        Text(source.episodes > 0 ? "\(GraphText.memories(source.episodes)) · \(String(localized: "\(source.written7d) new this week"))"
             : String(localized: "Nothing of it in memory yet"))
          .font(.caption).foregroundStyle(SecretsBadge.quietText).lineLimit(1).contrastProbe("health \(source.id) counts")
        GoogleSetupOffer(id: source.id)
      }
    }
  }

  private func line(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(label).foregroundStyle(SecretsBadge.quietText).contrastProbe("health \(source.id) \(label)")
      Spacer(minLength: 4)
      Text(value).monospacedDigit().lineLimit(1)
    }
    .font(.callout)
  }

  /// "Nov 11 · 8 days ago": the reader's day of the server's time and how many of his days back it is (the server's
  /// own age in days only when the time can't be read).
  private func when(_ iso: String, days: Double?) -> String {
    let day = HealthWords.day(iso)
    if let ago = When.daysAgo(iso) { return "\(day) · \(ago)" }
    guard let days else { return day }
    if days < 1 { return String(localized: "\(day) · today") }
    return String(localized: "\(day) · \(Int(days.rounded())) days ago")
  }

  @ViewBuilder private var status: some View {
    // As the page's other states (SecretsBadge): the system's orange and green words read under 4.5:1 on a light card.
    // Behind by how much its backup is ("8 days behind"); off: its module is off, nothing is expected from it.
    let behind = (source.dataAgeDays.map { $0 >= 1 ? String(localized: "\(Int($0.rounded())) days behind") : nil }.flatMap { $0 }
                   ?? String(localized: "Behind"), SecretsBadge.Tone.warn)
    let (text, tone): (String, SecretsBadge.Tone) = switch feed {
    case .behind?: behind
    case let f?: HealthWords.feed(f)
    case nil: source.status == "stale" ? behind : HealthWords.status(source.status, id: source.id)
    }
    SecretsBadge(text: text, tone: tone, probe: "health \(source.id) status")
      .help(feed == .onSave || (feed == nil && source.status == "manual" && source.id == "assistant") ? HealthWords.onSaveHelp
            : feed == .upload || (feed == nil && source.status == "manual") ? HealthWords.noScheduleHelp : "")
  }

  private var icon: String {
    switch source.id {
    case "telegram": "paperplane"
    case "groups": "person.3"
    case "email": "envelope"
    case "meetings": "waveform"
    case "assistant": "sparkles"
    case "location": "location"
    case "notes": "note.text"
    default: "tray"
    }
  }

  public init(source: GraphHealth.Source, feed: MemorySource.FeedState.Feed? = nil, lit: Bool = false) {
    self.source = source
    self.feed = feed
    self.lit = lit
  }
}

/// The sources of his memory, a row each (MemorySourceRow), in one card, in the server's order: Telegram's and
/// WhatsApp's history while it is off offers Import… (Import My History on that source); a connector (`cx-<id>`) has
/// the same row as the others: its state, its part of the import and Import…, Pause or Resume; under them, the way to Settings ▸ Connections
/// for the accounts' sign-ins (a link, not a copy of its rows). Its words are measured in the captures (TextContrast).
public struct MemorySources: View {
  public let sources: [MemoryOverview.Source]
  public let backend: SectionsBackend
  /// Settings ▸ Connections is there (the owner's, on a server with it).
  public var connections: Bool = true
  /// After Import My History closed: read the state again.
  public var refresh: () -> Void = {}
  @State private var open: HistorySource?
  @State private var model: ConnectionsModel?
  /// A connector's memory switch, sent and not answered yet (shown at once), and the server's words when it refused.
  @State private var switching: [String: Bool] = [:]
  @State private var problems: [String: String] = [:]
  @Environment(\.openConnections) private var openConnections

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      GraphCard(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(sources) { s in
            if s.id != sources.first?.id { Divider().padding(.leading, 40) }
            MemorySourceRow(source: s, importHistory: {
              guard let h = s.history else { return }
              model = ConnectionsModel(backend: backend)
              open = h
            }, memorySwitch: switching[s.id], problem: problems[s.id]) { on in setMemory(s, on) }
          }
        }
      }
      if sources.contains(where: { $0.optIn || $0.memoryOff }) {
        Text("Nothing is imported from a source that is off, or spent on it. Your cap applies once you turn it on.")
          .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("memory opt-in note")
      }
      if connections {
        NoteWithAction {
          Text("Accounts and their sign-ins are in Settings ▸ Connections.")
            .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("memory connections text")
        } action: {
          if let openConnections { Button("Open Connections…", action: openConnections) }
        }
      }
    }
    // A switch he set holds until the server's sources say the same (MemorySourceRow shows it at once).
    .onChange(of: sources) { _, now in
      for (id, want) in switching where now.first(where: { $0.id == id })?.connector?.memory?.on == want { switching[id] = nil }
    }
    .sheet(item: $open, onDismiss: { model = nil; refresh() }) { s in
      if let model { HistoryImportSheet(model: model, only: s) { open = nil } }
    }
  }

  /// A connector's memory on or off (`PUT /api/v1/connect/more/:id {memory}`), then the page reads its sources again.
  private func setMemory(_ s: MemoryOverview.Source, _ on: Bool) {
    guard let c = s.connector else { return }
    switching[s.id] = on
    problems[s.id] = nil
    Task {
      do { try await backend.setConnectorMemory(c.id, on: on) } catch {
        problems[s.id] = ConnectProblem(error).message
        switching[s.id] = nil
        refresh()
        return
      }
      // Followed until the page's sources say what he chose (onChange clears it), for up to 30 s.
      for _ in 0..<15 where switching[s.id] != nil {
        refresh()
        try? await Task.sleep(for: .seconds(2))
      }
      if switching[s.id] != nil {
        switching[s.id] = nil
        problems[s.id] = on ? String(localized: "Your server took the change but does not show it yet. Look again in a minute.")
          : String(localized: "Your server took the pause but does not show it yet. Look again in a minute.")
      }
    }
  }

  public init(sources: [MemoryOverview.Source], backend: SectionsBackend, connections: Bool = true, refresh: @escaping () -> Void = {}) {
    self.sources = sources
    self.backend = backend
    self.connections = connections
    self.refresh = refresh
  }
}

/// One source: its symbol and name, its state (the history's for Telegram and WhatsApp, as Import My History says it;
/// the connection's for the rest, as Settings ▸ Connections says it), its part of the import, and a key it lacks.
public struct MemorySourceRow: View {
  public let source: MemoryOverview.Source
  public let importHistory: () -> Void
  /// A connector's memory switch as he just set it (nil: as the server says).
  public var memorySwitch: Bool?
  /// Why the server refused his switch.
  public var problem: String?
  public var setMemory: (Bool) -> Void = { _ in }
  @State private var confirming = false

  /// A connector's memory as shown: his switch at once, else the server's.
  private var memory: MoreConnector.Memory? {
    guard var m = source.connector?.memory else { return nil }
    if let on = memorySwitch { m.on = on }
    return m
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      // A connector's, or an extension's without one listed: its description's icon; a legacy connection's own.
      Image(systemName: source.connector.map { MoreConnectorRow.symbol($0.id) }
            ?? (Extensions.described(source.id) != nil ? MoreConnectorRow.symbol(source.id) : ConnectionRow.symbol(source.connection?.id ?? source.id)))
        .foregroundStyle(.secondary).frame(width: 18)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        RowHeader {
          Text(source.connector?.title ?? MemoryImportText.name(source.id)).lineLimit(1).contrastProbe(probe("name"))
        } badge: {
          badge
        } action: {
          if let m = memory { connectorButton(m) }
          else if source.optIn { Button("Import…", action: importHistory) }
          // feature: connect.google_setup
          else if let c = source.connection, c.id == "google", c.state != .connected { Button("Set Up Google…") { GoogleSetupRouter.shared.open() } }
        }
        if let m = memory {
          // A connector: what is imported of what it fetched, or what waits for him; why the import is paused.
          Text(ConnectorMemoryText.progress(m, import: source.progress)).font(.caption).monospacedDigit().foregroundStyle(SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe(probe("progress"))
          if m.on, let paused = source.pause, case let why = MemoryImportText.pauseReason(paused), !why.isEmpty {
            Text(why).font(.caption).foregroundStyle(SecretsBadge.warnText)
              .fixedSize(horizontal: false, vertical: true).contrastProbe(probe("paused"))
          }
        } else if let p = source.progress, p.total > 0 {
          Text(p.done >= p.total ? String(localized: "\(p.total) conversation-days imported") : String(localized: "\(p.done) of \(p.total) conversation-days"))
            .font(.caption).monospacedDigit().foregroundStyle(SecretsBadge.quietText).contrastProbe(probe("progress"))
        }
        if source.on, !source.missingKeys.isEmpty {
          Text("Needs the \(source.missingKeys.map(\.label).formatted(.list(type: .and)))")
            .font(.caption).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true).contrastProbe(probe("key"))
        }
        if let problem {
          Text(problem).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).contrastProbe(probe("problem"))
        }
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    .confirmationDialog(String(localized: "Import \(source.connector?.title ?? "") into memory?"), isPresented: $confirming) {
      Button("Import") { setMemory(true) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(memory.map { ConnectorMemoryText.confirm($0) } ?? "")
    }
  }

  /// A connector's one button, as the others have theirs: Import… while its memory is off and nothing is in it (after
  /// the confirmation), Resume while it is paused by him, Pause while it is on.
  @ViewBuilder private func connectorButton(_ m: MoreConnector.Memory) -> some View {
    let busy = memorySwitch != nil
    HStack(spacing: 6) {
      if busy { ProgressView().controlSize(.small) }
      if m.on { Button("Pause") { setMemory(false) }.disabled(busy) }
      else if m.episodes > 0 { Button("Resume") { setMemory(true) }.disabled(busy) }
      else { Button("Import…") { confirming = true }.disabled(busy) }
    }
  }

  @ViewBuilder private var badge: some View {
    if let c = source.connector, let m = memory {
      // Signed out, as Connections says it.
      // Its memory's words, not its backup's (HistoryBadge): in memory, being added, or not.
      let b: (text: String, tone: SecretsBadge.Tone) = c.needsSignin && !c.off ? MoreConnectorRow.badge(c)
        : !m.on && m.episodes > 0 ? (String(localized: "Paused"), .off)
        : !m.on ? (String(localized: "Not in memory"), .off)
        : source.pause != nil ? (String(localized: "Paused"), .warn)
        : m.ready > 0 || (source.progress.map { $0.done < $0.total } ?? false) ? (String(localized: "Adding to memory"), .busy)
        // On, and nothing fetched yet: not "In memory" beside "Nothing fetched yet".
        : m.episodes == 0 ? (String(localized: "Waiting for its first run"), .busy)
        : (String(localized: "In memory"), .good)
      SecretsBadge(text: b.text, tone: b.tone, probe: probe("badge"))
    } else if source.history != nil {
      HistoryBadge(history: source.connection?.history, probe: probe("badge"))
    } else if let c = source.connection {
      let b = ConnectionRow.badge(c)
      SecretsBadge(text: b.text, tone: b.tone, probe: probe("badge"))
    } else if source.progress != nil {
      let b: (text: String, tone: SecretsBadge.Tone) = (String(localized: "Adding to memory"), .busy)
      SecretsBadge(text: b.text, tone: b.tone, probe: probe("badge"))
    }
  }

  /// Its words' names in a capture's contrast log (TextContrast; nothing is recorded outside the captures).
  private func probe(_ what: String) -> String { "memory \(source.id) \(what)" }

  public init(source: MemoryOverview.Source, importHistory: @escaping () -> Void, memorySwitch: Bool? = nil, problem: String? = nil,
              setMemory: @escaping (Bool) -> Void = { _ in }) {
    self.source = source
    self.importHistory = importHistory
    self.memorySwitch = memorySwitch
    self.problem = problem
    self.setMemory = setMemory
  }
}

extension EnvironmentValues {
  /// Opens Settings ▸ Connections (the Mac's Settings window; the iPhone's Settings tab); nil: no such way here.
  @Entry public var openConnections: (() -> Void)? = nil
}

// feature: connect.google_setup
/// On a Gmail, Calendar or Contacts card while Google is not connected (on a server with Connections, for its owner):
/// the guided Google setup, one click away.
public struct GoogleSetupOffer: View {
  let id: String
  public init(id: String) { self.id = id }

  public var body: some View {
    if ["gmail", "email", "calendar", "contacts"].contains(id), GoogleSetupNeed.shown {
      Button("Set Up Google…") { GoogleSetupRouter.shared.open() }
        .padding(.top, 2)
    }
  }
}
