import SwiftUI
import SuslikKit

// feature: connect.list
/// The first run's optional "Connect your sources": Google, Telegram and WhatsApp, each with one line on what it gives
/// Suslik, its state, Connect (the same sheet its Settings ▸ Connections row opens, never a copy) and Skip; then Add a
/// Connector… for the rest. Never in the way: Done is always there, and a sign-in still running goes on.
///
/// Shown once per server on this Mac (SourcesStepMemory), only when the server answers Connections: as a sheet in the
/// main window after this Mac signs in (ConnectSourcesSheet), and as a card at the end of "Run Suslik on This Mac"
/// (SourcesFirstRun). Built from the shared pieces like the rest of Connections (ConnectionsGuardTests).

/// The rows, for the sheet and the card. The host polls the list (as Settings ▸ Connections does while it is open).
public struct ConnectSources: View {
  let model: ConnectionsModel
  let server: String
  @State private var skipped: Set<String>
  @State private var sheet: MoreSheet?
  @Environment(\.openSecret) private var openSecret
  private let memory: SourcesStepMemory

  public init(model: ConnectionsModel, server: String, memory: SourcesStepMemory = SourcesStepMemory()) {
    self.model = model; self.server = server; self.memory = memory
    _skipped = State(initialValue: memory.skipped(server))
  }

  /// The step's sources, in its order.
  static let sources = ["google", "telegram", "whatsapp"]

  /// The server can't be reached: said once, and nothing waits on it.
  static var offline: String {
    String(localized: "You're offline, or your server can't be reached. You can connect these later in Settings ▸ Connections.")
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ConnectOfflineNote(model: model, text: Self.offline)
      ForEach(Self.sources.filter { model[$0] != nil }, id: \.self) { id in
        if let c = model[id] { row(c) }
        Divider()
      }
      ConnectorRowLayout(symbol: "plus.circle", title: String(localized: "More connectors"), probe: "setup more") {
        // The catalog draws from what is known (kept or shipped) and says when it is offline.
        Button("Add a Connector…") { sheet = .catalog }
      } below: {
        Text("Slack, Garmin, your own MCP server and more.").font(.callout).foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("setup more blurb")
      }
    }
    .sheet(item: $sheet) { s in MoreSheetContent(sheet: s, model: model) { sheet = nil } }
  }

  @ViewBuilder private func row(_ c: Connection) -> some View {
    let login = model.login(c.id)
    let active = login.map { !$0.finished && $0.state != .cancelled } ?? false
    let connected = c.state == .connected
    let skip = skipped.contains(c.id)
    ConnectorRowLayout(symbol: ConnectionRow.symbol(c.id), title: Self.title(c.id),
                       badge: model.known ? Self.badge(c, active: active, skipped: skip) : skip ? Self.badge(c, active: false, skipped: true) : ConnectionRow.checking,
                       probe: "setup \(c.id)") {
      if c.state == .switching {
        ProgressView().controlSize(.small)
      } else if !connected {
        HStack(spacing: 8) {
          if !skip && !active { Button("Skip") { skipped.insert(c.id); memory.skip(c.id, on: server) } }
          Button(ConnectionRow.action(c, active: active)) { connect(c) }
            .disabled(!model.known || model.offline)
            .help(model.offline ? Self.offline : "")
        }
      }
    } below: {
      Text(Self.blurb(c.id)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        .contrastProbe("setup \(c.id) blurb")
      if connected, let a = Self.account(c) {
        Text(a).font(.callout).textSelection(.enabled).contrastProbe("setup \(c.id) account")
      }
      if active, let login, [.starting, .waiting, .openURL].contains(login.state), !login.message.isEmpty {
        ConnectWorking(text: login.message)
      }
      if let e = model.errors[c.id] {
        Text(e).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
  }

  /// Into the source's own flow: Google through its one entry point, Telegram and WhatsApp through their sheets.
  private func connect(_ c: Connection) {
    if c.id == "google" {
      ConnectionRow.connectGoogle(c, openSecret: openSecret) { sheet = .connection($0) }
    } else if let s = ConnectSheet(rawValue: c.id) {
      sheet = .connection(s)
    }
  }

  static func title(_ id: String) -> String {
    switch id {
    case "google": "Google"
    case "telegram": "Telegram"
    case "whatsapp": "WhatsApp"
    default: id
    }
  }

  /// What each one gives Suslik, in one line.
  static func blurb(_ id: String) -> String {
    switch id {
    case "google": String(localized: "Gmail, Calendar and Contacts: Suslik remembers your mail and knows your calendar.")
    case "telegram": String(localized: "Suslik remembers your Telegram chats.")
    case "whatsapp": String(localized: "Suslik remembers your WhatsApp chats, from your phone's backup.")
    default: ""
    }
  }

  /// Connected, skipped, signing in, or the state as Settings ▸ Connections says it.
  static func badge(_ c: Connection, active: Bool, skipped: Bool) -> (text: String, tone: SecretsBadge.Tone) {
    if c.state == .connected { return (String(localized: "Connected"), .good) }
    if active { return (String(localized: "Signing in"), .off) }
    if skipped { return (String(localized: "Skipped"), .off) }
    return ConnectionRow.badge(c)
  }

  /// The account it is connected to: the accounts' addresses or names, else the server's "Connected: …".
  static func account(_ c: Connection) -> String? {
    let names = c.accounts.map { $0.email.isEmpty ? $0.label : $0.email }.filter { !$0.isEmpty }
    if !names.isEmpty { return names.joined(separator: ", ") }
    let d = c.detail.trimmingCharacters(in: .whitespaces)
    guard let colon = d.firstIndex(of: ":") else { return nil }
    let rest = d[d.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    return rest.isEmpty ? nil : rest
  }
}

/// The step as a sheet over the main window, after this Mac signs in to a server.
public struct ConnectSourcesSheet: View {
  @State private var model: ConnectionsModel
  let server: String
  var memory = SourcesStepMemory()
  let close: () -> Void

  /// [seed]: the answer that let the step be offered, drawn at once.
  public init(backend: SectionsBackend, server: String, seed: Connections?, close: @escaping () -> Void) {
    _model = State(initialValue: ConnectionsModel(backend: backend, cache: ConnectCache(server: server), bundled: true, seed: seed))
    self.server = server; self.close = close
  }

  /// For pictures and tests: a model already loaded.
  public init(model: ConnectionsModel, server: String, memory: SourcesStepMemory = SourcesStepMemory(), close: @escaping () -> Void = {}) {
    _model = State(initialValue: model)
    self.server = server; self.memory = memory; self.close = close
  }

  public var body: some View {
    SecretsSheet(title: String(localized: "Connect Your Sources"), width: 580, close: close) {
      Text("Optional. You can connect any of these later in Settings ▸ Connections.").foregroundStyle(SecretsBadge.quietText)
        .fixedSize(horizontal: false, vertical: true).contrastProbe("setup subtitle")
      ConnectSources(model: model, server: server, memory: memory).padding(.vertical, 4)
    }
    .task(id: model.round) { await model.poll() }
    .onDisappear { model.stop() }
  }
}
