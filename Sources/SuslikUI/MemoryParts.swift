import SwiftUI
import SuslikKit

// feature: graphs.debug, memory.page
/// One source of the graph: its freshness, its newest data and last backup, its counts.
public struct SourceCard: View {
  public let source: GraphHealth.Source

  public var body: some View {
    GraphCard(padding: 12) {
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
          // The backup's last write into the graph: not the import into memory (the Memory import card's).
          line(String(localized: "Last backup"), when(w, days: source.ageDays))
        }
        Text("\(source.episodes.formatted()) episodes · \(String(localized: "\(source.written7d) new this week"))")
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

  /// "Nov 11 · 8 days ago".
  private func when(_ iso: String, days: Double?) -> String {
    let day = HealthWords.day(iso)
    guard let days else { return day }
    if days < 1 { return String(localized: "\(day) · today") }
    return String(localized: "\(day) · \(Int(days.rounded())) days ago")
  }

  @ViewBuilder private var status: some View {
    // As the page's other states (SecretsBadge): the system's orange and green words read under 4.5:1 on a light card.
    // Behind by how much its backup is ("8 days behind"); off: its module is off, nothing is expected from it.
    let (text, tone): (String, SecretsBadge.Tone) = switch source.status {
    case "stale": (source.dataAgeDays.map { $0 >= 1 ? String(localized: "\(Int($0.rounded())) days behind") : nil }.flatMap { $0 }
                   ?? String(localized: "Behind"), .warn)
    case "manual": (String(localized: "As written"), .off)
    case "off": (String(localized: "Off"), .off)
    default: (String(localized: "Up to date"), .good)
    }
    SecretsBadge(text: text, tone: tone, probe: "health \(source.id) status")
      .help(source.status == "manual" ? String(localized: "Written by hand or by Суслик, not by an import: never behind.") : "")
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

  public init(source: GraphHealth.Source) {
    self.source = source
  }
}

/// The sources of his memory, a row each (MemorySourceRow), in one card: Telegram's and WhatsApp's history while it is
/// off offers Import… (Import My History on that source); under them, the way to Settings ▸ Connections for the
/// accounts' sign-ins (a link, not a copy of its rows). Its words are measured in the captures (TextContrast).
public struct MemorySources: View {
  public let sources: [MemoryOverview.Source]
  public let backend: SectionsBackend
  /// Settings ▸ Connections is there (the owner's, on a server with it).
  public var connections: Bool = true
  /// After Import My History closed: read the state again.
  public var refresh: () -> Void = {}
  @State private var open: HistorySource?
  @State private var model: ConnectionsModel?
  @Environment(\.openConnections) private var openConnections

  public var body: some View {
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
        NoteWithAction {
          Text("Accounts and their sign-ins are in Settings ▸ Connections.")
            .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("memory connections text")
        } action: {
          if let openConnections { Button("Open Connections…", action: openConnections) }
        }
      }
    }
    .sheet(item: $open, onDismiss: { model = nil; refresh() }) { s in
      if let model { HistoryImportSheet(model: model, only: s) { open = nil } }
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

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: ConnectionRow.symbol(source.connection?.id ?? source.id)).foregroundStyle(.secondary).frame(width: 18)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        RowHeader {
          Text(MemoryImportText.name(source.id)).lineLimit(1).contrastProbe(probe("name"))
        } badge: {
          badge
        } action: {
          if source.optIn { Button("Import…", action: importHistory) }
          // feature: connect.google_setup
          else if let c = source.connection, c.id == "google", c.state != .connected { Button("Set Up Google…") { GoogleSetupRouter.shared.open() } }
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

  public init(source: MemoryOverview.Source, importHistory: @escaping () -> Void) {
    self.source = source
    self.importHistory = importHistory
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
