import SwiftUI
import SuslikKit

// feature: graphs.debug, memory.page
/// One source of the graph: its freshness, its newest data and last backup, its counts.
public struct SourceCard: View {
  public let source: GraphHealth.Source
  /// Its source's state (feature: memory.sources), the one every screen reads; nil: a source the sources list does
  /// not have (read directly, or one only data health knows), said by data health's own status.
  public var state: SourceState?
  /// The service it comes from, when that is not connected: "Not connected", never "Up to date" (HealthWords.badge).
  public var unconnected: String? = nil
  /// Under the pointer, opening its setup.
  public var lit = false

  public var body: some View {
    GraphCard(padding: 12, lit: lit) {
      VStack(alignment: .leading, spacing: 6) {
        // One layout for every tile: its name, then its state on a line of its own.
        HStack(spacing: 8) {
          Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
          Text(HealthWords.source(source.id, label: source.label)).font(.headline).lineLimit(1).contrastProbe("health \(source.id) name")
        }
        status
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
    let (text, tone) = state.map { HealthWords.badge($0, reading: source.catalog.flatMap(MemorySourceStates.reading) ?? MemorySourceStates.reading(source.id),
                                                     unconnected: unconnected) } ?? healthWords
    SecretsBadge(text: text, tone: tone, probe: "health \(source.id) status", wraps: true)
      .help(state.map(HealthWords.help) ?? (source.status != "manual" ? "" : source.id == "assistant" ? HealthWords.onSaveHelp : HealthWords.noScheduleHelp))
  }

  /// Data health's own word, for a graph source the sources list does not have.
  private var healthWords: (text: String, tone: SecretsBadge.Tone) {
    switch source.status {
    case "stale": (source.dataAgeDays.map { $0 >= 1 ? String(localized: "\(Int($0.rounded())) days behind") : nil }.flatMap { $0 }
                   ?? String(localized: "Behind"), .warn)
    default: HealthWords.status(source.status, id: source.id)
    }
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

  public init(source: GraphHealth.Source, state: SourceState? = nil, unconnected: String? = nil, lit: Bool = false) {
    self.source = source
    self.state = state
    self.unconnected = unconnected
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
  /// A source's own page (its setup: feeding, backup, what it includes); nil where there is none to open.
  public var openSource: ((String) -> Void)? = nil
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
            }, memorySwitch: switching[s.id], problem: problems[s.id], open: openSource.map { o in { o(s.id) } }) { on in setMemory(s, on) }
          }
        }
      }
      if sources.contains(where: { $0.optIn || $0.memoryOff }) {
        Text("Nothing from a source goes into your memory until you turn it on, and your cap counts a source only once it is on.")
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
      for (id, want) in switching where now.first(where: { $0.id == id }).flatMap({ $0.state?.on ?? $0.connector?.memory?.on }) == want { switching[id] = nil }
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

  public init(sources: [MemoryOverview.Source], backend: SectionsBackend, connections: Bool = true, refresh: @escaping () -> Void = {},
              openSource: ((String) -> Void)? = nil) {
    self.sources = sources
    self.backend = backend
    self.connections = connections
    self.refresh = refresh
    self.openSource = openSource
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
  /// Its own page, a click on the chevron at the row's end; nil: none.
  public var open: (() -> Void)? = nil
  @State private var confirming = false

  /// A connector's memory as shown: his switch at once, else its state's `on` (the connector's own copy only from an
  /// older server).
  private var memory: MoreConnector.Memory? {
    guard var m = source.connector?.memory else { return nil }
    if let on = memorySwitch ?? source.state?.on { m.on = on }
    return m
  }

  /// "Up to date · 12,000 conversations": its memory state, the words every screen says it in.
  /// Its history still being read in (done of total): "Up to date" is never said beside it (Android's rule too).
  /// The import's own count wins: a connector's `ready` is only asked when the import does not count the source.
  private var reading: (done: Int, total: Int)? {
    if let p = source.progress { return p.total > 0 && p.done < p.total ? (p.done, p.total) : nil }
    if let m = memory, m.on, m.ready > 0 { return (m.episodes, m.episodes + m.ready) }
    return nil
  }

  /// What one counted thing of it is: its state's unit, else a connector's day, else the source's own
  /// ("412 days", "1,200 threads"; never a chat's noun for what is not a chat).
  static func unit(_ source: MemoryOverview.Source) -> String {
    source.state?.unit ?? (source.connector != nil ? "day" : SourceState.unit(source.id))
  }

  /// Its part of the import where no state says it (an older server): "412 of 1,240 days", "1,240 threads in memory".
  static func progressLine(_ p: MemoryImport.Source, unit: String) -> String {
    p.done >= p.total ? String(localized: "\(HealthWords.count(p.total, unit)) in memory")
      : String(localized: "\(p.done.formatted()) of \(HealthWords.count(p.total, unit))")
  }

  /// Its state as shown: his switch at once while it is on its way.
  private var shownState: SourceState? {
    guard let st = source.state else { return nil }
    return memorySwitch.map { on -> SourceState in var s = st; s.on = on; if !on { s.feed = .off }; return s } ?? st
  }

  /// A row's state words: its badge, and its count ("12,000 conversations"); while its history is still read in and it
  /// would say "Up to date", "Importing" and "Importing · 500 of 1,700 conversations" instead.
  public static func words(_ st: SourceState, reading: (done: Int, total: Int)?) -> (badge: (text: String, tone: SecretsBadge.Tone), count: String?) {
    if st.feed == .current, let r = reading {
      return (HealthWords.badge(st, reading: r, unconnected: nil), String(localized: "\(r.done.formatted()) of \(HealthWords.count(r.total, st.unit))"))
    }
    return (HealthWords.badge(st, reading: nil, unconnected: nil), HealthWords.count(st))
  }

  private var stateLine: String? {
    guard let shown = shownState else { return nil }
    // The badge says its feed: its line, the count, then its backup's or sign-in's own state.
    // Its sign-in only when it is not connected, said plainly ("Fireflies not connected"), first: nothing new can come.
    if let c = unconnected { return HealthWords.notConnected(c, shown) }
    let other: String? = source.connector?.memory != nil ? nil
      : source.history != nil ? HistoryBadge.badge(source.connection?.history).text : nil
    return [Self.words(shown, reading: reading).count, other].compactMap { $0 }.joined(separator: " · ")
  }

  /// The service it comes from, when it is not connected (a connection, not a history or a connector): nothing new can
  /// come in, so the row never says "Up to date".
  private var unconnected: String? {
    guard source.connector == nil, source.history == nil, let c = source.connection, ConnectionRow.badge(c).tone != .good else { return nil }
    return c.title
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
        if let line = stateLine {
          Text(line).font(.caption).monospacedDigit().foregroundStyle(SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe(probe("state"))
        }
        if let m = memory, source.state == nil {
          // An older server: what is imported of what it fetched, or what waits for him; why the import is paused.
          Text(ConnectorMemoryText.progress(m, import: source.progress)).font(.caption).monospacedDigit().foregroundStyle(SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe(probe("progress"))
        } else if let p = source.progress, p.total > 0, source.state == nil {
          // With a state, its line already says the count (and "Importing · 500 of 1,700" while it reads in): a
          // second count beside it would be a second, different number for one source.
          Text(Self.progressLine(p, unit: Self.unit(source)))
            .font(.caption).monospacedDigit().foregroundStyle(SecretsBadge.quietText).contrastProbe(probe("progress"))
        }
        if let m = memory, m.on, let paused = source.pause, case let why = MemoryImportText.pauseReason(paused), !why.isEmpty {
          Text(why).font(.caption).foregroundStyle(SecretsBadge.warnText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe(probe("paused"))
        }
        if source.on, !source.missingKeys.isEmpty {
          Text("Needs the \(source.missingKeys.map(\.label).formatted(.list(type: .and)))")
            .font(.caption).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true).contrastProbe(probe("key"))
        }
        if let problem {
          Text(problem).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).contrastProbe(probe("problem"))
        }
      }
      if let open {
        Button(action: open) {
          Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Open \(source.connector?.title ?? MemoryImportText.name(source.id))"))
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
      switch Self.button(on: m.on, capPaused: source.pause != nil, inMemory: (source.state?.count ?? m.episodes) > 0) {
      case .pause: Button("Pause") { setMemory(false) }.disabled(busy)
      case .resume: Button("Resume") { setMemory(true) }.disabled(busy)
      case .importIt: Button("Import…") { confirming = true }.disabled(busy)
      case nil: EmptyView()
      }
    }
  }

  public enum RowButton { case pause, resume, importIt }

  /// A connector's one button by its state: Pause while it runs; none while the cap has paused it (its line says until
  /// when; the cap is his to change, not this switch); Resume when he paused it; Import… before anything is in memory.
  /// Never "Pause" beside "Paused".
  public static func button(on: Bool, capPaused: Bool, inMemory: Bool) -> RowButton? {
    if on { return capPaused ? nil : .pause }
    return inMemory ? .resume : .importIt
  }

  /// A connector's badge: signed out as Connections says it; paused by the cap; else its state's feed (his switch at
  /// once while it is on its way); an older server's connector copy only when there is no state.
  private func connectorBadge(_ c: MoreConnector, _ m: MoreConnector.Memory) -> (text: String, tone: SecretsBadge.Tone) {
    if c.needsSignin && !c.off { return MoreConnectorRow.badge(c) }
    if source.pause != nil && m.on { return (String(localized: "Paused"), .warn) }
    if let st = shownState { return HealthWords.badge(st, reading: reading, unconnected: nil) }
    return !m.on && m.episodes > 0 ? (String(localized: "Paused"), .off)
      : !m.on ? (String(localized: "Not in memory"), .off)
      : m.ready > 0 || (source.progress.map { $0.done < $0.total } ?? false) ? (String(localized: "Adding to memory"), .busy)
      // On, and nothing fetched yet: not "In memory" beside "Nothing fetched yet".
      : m.episodes == 0 ? (String(localized: "Waiting for its first run"), .busy)
      : (String(localized: "In memory"), .good)
  }

  @ViewBuilder private var badge: some View {
    if let c = source.connector, let m = memory {
      // Signed out, as Connections says it.
      // Its memory's words, not its backup's (HistoryBadge): in memory, being added, or not.
      let b = connectorBadge(c, m)
      SecretsBadge(text: b.text, tone: b.tone, probe: probe("badge"), wraps: true)
    } else if let st = shownState {
      // Its memory, in the words every screen says it (its backup or sign-in is on the line below).
      let b = HealthWords.badge(st, reading: reading, unconnected: unconnected)
      SecretsBadge(text: b.text, tone: b.tone, probe: probe("badge"), wraps: true)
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
              open: (() -> Void)? = nil, setMemory: @escaping (Bool) -> Void = { _ in }) {
    self.source = source
    self.importHistory = importHistory
    self.memorySwitch = memorySwitch
    self.problem = problem
    self.open = open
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
