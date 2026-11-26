import SwiftUI
import SuslikKit

// feature: connect.list
/// More connectors (SuslikKit ConnectMore.swift): Settings ▸ Connections' "More Connectors" (the ones he connected and
/// his own MCP servers, with Disconnect and Remove), the catalog Add a Connector… opens there and from the first run's
/// step, a connector's sheet drawn from what the server says (its steps, link and fields, so a new connector needs no
/// new app), and the sheet for his own MCP server.
///
/// Built from the shared pieces only (ConnectorRowLayout, SecretsBadge for every state, SecretsSheet for every sheet),
/// like the rest of Connections (ConnectionsGuardTests). A value typed into a secret field is sent once and emptied.

extension EnvironmentValues {
  /// Opens where this device's own MCP servers are set up (the Mac: Settings ▸ Tools); nil where there are none: the
  /// catalog leaves the row out.
  @Entry public var openLocalTools: (() -> Void)? = nil
}

/// What the catalog, the section and the first run's step open.
enum MoreSheet: Identifiable, Hashable {
  /// A connector's form, by id.
  case connector(String)
  /// His own MCP server.
  case custom
  /// One of the six connections' own sheets (the bot's, from the catalog; Google's, Telegram's and WhatsApp's, from
  /// the first run's step).
  case connection(ConnectSheet)
  /// The guided Google setup (the first run's step: Google's Connect), from that step.
  case google(GoogleSetup.Step?)
  case catalog

  var id: String {
    switch self {
    case .connector(let id): "connector." + id
    case .custom: "custom"
    case .connection(let s): "connection." + s.rawValue
    case .google: "google"
    case .catalog: "catalog"
    }
  }
}

/// Every sheet of More connectors, as the catalog, the section and the first run's step open them.
struct MoreSheetContent: View {
  let sheet: MoreSheet
  let model: ConnectionsModel
  let close: () -> Void

  var body: some View {
    switch sheet {
    case .connector(let id): MoreConnectorSheet(id: id, model: model, close: close)
    case .custom: CustomServerSheet(model: model, close: close)
    case .connection(let s): ConnectSheetContent(kind: s, model: model, close: close)
    case .google(let start): GoogleSetupSheet(connections: model, start: start) { _ in close(); Task { await model.load() } }
    case .catalog: ConnectorCatalogSheet(model: model, close: close)
    }
  }
}

// MARK: - Settings ▸ Connections

/// "More Connectors": the connectors he connected (each account with Disconnect) and his own MCP servers (Remove), and
/// Add a Connector….
struct MoreConnectorsSection: View {
  let model: ConnectionsModel
  let more: MoreConnections
  @State private var sheet: MoreSheet?

  var body: some View {
    Section {
      ForEach(more.touched) { c in MoreConnectorRow(connector: c, model: model, open: { sheet = .connector(c.id) }) }
      ForEach(more.custom) { s in CustomServerRow(server: s, model: model) }
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("Slack, Garmin, your own MCP server and more.").font(.callout).foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("more blurb")
        Spacer(minLength: 8)
        Button("Add a Connector…") { sheet = .catalog }
      }
      .sheet(item: $sheet) { s in MoreSheetContent(sheet: s, model: model) { sheet = nil } }
    } header: {
      Text("More Connectors")
    } footer: {
      Text("What each one can read is in its sheet. The assistant writes anywhere only after you approve the text.")
        .font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("more footer")
    }
  }
}

/// One connector: its state, what it adds, the server's sentence, its accounts (each with Disconnect), the keys it
/// still needs, and Connect….
struct MoreConnectorRow: View {
  let connector: MoreConnector
  let model: ConnectionsModel
  let open: () -> Void
  /// A sheet the row is in, closed before Settings opens on a key.
  var before: () -> Void = {}
  @State private var disconnecting: MoreConnector.Account?

  private var c: MoreConnector { connector }
  private var working: Bool { model.working.contains(ConnectionsModel.moreKey(c.id)) }

  var body: some View {
    ConnectorRowLayout(symbol: Self.symbol(c.id), title: c.title, badge: model.known ? Self.badge(c) : ConnectionRow.checking, probe: c.id) {
      if working {
        ProgressView().controlSize(.small)
      } else if c.connectable {
        Button(Self.action(c)) { open() }.disabled(!model.known || model.offline)
      }
    } below: {
      if !c.blurb.isEmpty {
        Text(c.blurb).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("\(c.id) blurb")
      }
      if Self.showsDetail(c) {
        Text(c.detail).font(.callout).foregroundStyle(c.state == .failed ? SecretsBadge.badText : Color.primary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("\(c.id) detail")
      }
      ForEach(c.accounts) { a in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(a.name).font(.callout).textSelection(.enabled).contrastProbe("\(c.id) account")
          Button("Disconnect…") { disconnecting = a }.controlSize(.small).disabled(working || model.offline)
        }
      }
      if model.known { NeededKeyButtons(keys: c.needsKeys, before: before) }
      if let e = model.errors[ConnectionsModel.moreKey(c.id)] {
        Text(e).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
    .confirmationDialog(Text("Disconnect \(disconnecting?.name ?? "") from \(c.title)?"),
                        isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } })) {
      Button("Disconnect", role: .destructive) {
        let a = disconnecting
        Task { await model.disconnectMore(c.id, account: a?.label) }
      }
    } message: {
      Text("Suslik stops reading it. What it already remembers stays. You can connect it again anytime.")
    }
  }

  static func symbol(_ id: String) -> String {
    switch id {
    case "slack": "number"
    case "garmin": "heart.text.square"
    case "fireflies": "waveform.badge.mic"
    case "flights": "airplane"
    default: "puzzlepiece.extension"
    }
  }

  static func badge(_ c: MoreConnector) -> (text: String, tone: SecretsBadge.Tone) {
    switch c.state {
    case .connected: (String(localized: "Connected"), .good)
    case .waiting: (String(localized: "Waiting for you"), .warn)
    case .failed: (String(localized: "Failed"), .bad)
    case .unavailable: (String(localized: "Unavailable"), .off)
    case .off: c.needsKeys.isEmpty ? (String(localized: "Not connected"), .off) : (String(localized: "Needs a key"), .warn)
    }
  }

  /// The badge's word in English, as the server would say it.
  static func englishBadge(_ c: MoreConnector) -> String {
    switch c.state {
    case .connected: "Connected"
    case .waiting: "Waiting for you"
    case .failed: "Failed"
    case .unavailable: "Unavailable"
    case .off: c.needsKeys.isEmpty ? "Not connected" : "Needs a key"
    }
  }

  static func action(_ c: MoreConnector) -> String {
    switch c.state {
    case .waiting: String(localized: "Continue…")
    case .failed: String(localized: "Try Again…")
    case .connected: String(localized: "Add Account…")
    default: String(localized: "Connect…")
    }
  }

  /// The server's sentence, unless it says only what the badge says, only names the accounts listed under it
  /// ("Connected: Acme (ann)"), or only the keys the Set buttons name.
  static func showsDetail(_ c: MoreConnector) -> Bool {
    let d = c.detail.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".…"))
    let low = d.lowercased()
    if d.isEmpty || [badge(c).text, englishBadge(c)].map({ $0.lowercased() }).contains(low) { return false }
    if !c.accounts.isEmpty, c.accounts.allSatisfy({ low.contains($0.name.lowercased()) }),
       low.count <= c.accounts.reduce(0, { $0 + $1.name.count + 2 }) + 12 { return false }
    let labels = c.needsKeys.map { $0.label.lowercased() }
    if !labels.isEmpty, labels.allSatisfy(low.contains), low.count <= labels.reduce(0) { $0 + $1.count } + 8 * labels.count + 8 { return false }
    return true
  }
}

/// One of his own MCP servers: its name and state, where it is and how many tools it gave, and Remove.
struct CustomServerRow: View {
  let server: CustomServer
  let model: ConnectionsModel
  @State private var removing = false

  private var key: String { ConnectionsModel.customKey + "." + server.id }

  var body: some View {
    let s = server
    ConnectorRowLayout(symbol: "server.rack", title: s.name, badge: Self.badge(s), probe: "custom \(s.id)") {
      if model.working.contains(key) { ProgressView().controlSize(.small) } else { Button("Remove…") { removing = true }.disabled(model.offline) }
    } below: {
      Text(verbatim: s.host + " · " + String(localized: "\(s.tools) tools")).font(.callout).foregroundStyle(SecretsBadge.quietText)
        .textSelection(.enabled).contrastProbe("custom \(s.id) host")
      if s.state == .failed, !s.detail.isEmpty {
        Text(s.detail).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
      if let e = model.errors[key] {
        Text(e).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
    .confirmationDialog(Text("Remove \(s.name)?"), isPresented: $removing) {
      Button("Remove", role: .destructive) { Task { await model.removeCustom(s.id) } }
    } message: {
      Text("The assistant can no longer use its tools, and its key is deleted from your server.")
    }
  }

  static func badge(_ s: CustomServer) -> (text: String, tone: SecretsBadge.Tone) {
    s.state == .connected ? (String(localized: "Connected"), .good) : (String(localized: "Failed"), .bad)
  }
}

// MARK: - The catalog

/// Add a Connector: the connections not in the first run's step (the Telegram bot, meeting notes, Tailscale, each with
/// its own sheet or switch), every connector the server offers, his own MCP server, and the MCP servers on this Mac
/// (Settings ▸ Tools).
public struct ConnectorCatalogSheet: View {
  let model: ConnectionsModel
  let close: () -> Void
  @State private var sheet: MoreSheet?
  @Environment(\.openLocalTools) private var openLocalTools

  public init(model: ConnectionsModel, close: @escaping () -> Void) { self.model = model; self.close = close }

  /// The first run's step has these.
  static let inSetup: Set<String> = ["google", "telegram", "whatsapp"]

  public var body: some View {
    SecretsSheet(title: String(localized: "Add a Connector"), width: 580, close: close) {
      ConnectOfflineNote(model: model, text: ConnectSources.offline)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          let others = model.list?.connections.filter { !Self.inSetup.contains($0.id) } ?? []
          ForEach(others) { c in
            ConnectionRow(connection: c, model: model, open: { sheet = .connection($0) })
            Divider()
          }
          ForEach(model.list?.more?.connectors ?? []) { c in
            MoreConnectorRow(connector: c, model: model, open: { sheet = .connector(c.id) }, before: close)
            Divider()
          }
          custom
          if let openLocalTools {
            Divider()
            ConnectorRowLayout(symbol: "desktopcomputer", title: String(localized: "MCP servers on this Mac"), probe: "local") {
              Button("Open Tools…") { close(); openLocalTools() }
            } below: {
              Text("Tools on this Mac, like a browser, set up in Settings ▸ Tools.").font(.callout).foregroundStyle(SecretsBadge.quietText)
                .fixedSize(horizontal: false, vertical: true).contrastProbe("local blurb")
            }
          }
        }
        .padding(.vertical, 4)
        // The scroller clear of the buttons.
        .padding(.trailing, 14)
      }
      .frame(minHeight: 320, idealHeight: Self.height, maxHeight: 900)
      if let p = model.loadProblem, model.list == nil {
        Text(p.message).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
      }
    }
    .sheet(item: $sheet) { s in MoreSheetContent(sheet: s, model: model) { sheet = nil } }
  }

  static let height: CGFloat = 560

  @ViewBuilder private var custom: some View {
    let more = model.list?.more
    ConnectorRowLayout(symbol: "server.rack", title: String(localized: "Your own MCP server"), probe: "custom") {
      // Shipped catalog: whether this server takes one is not known yet.
      if !model.known || more?.customAvailable == true { Button("Add…") { sheet = .custom }.disabled(!model.known || model.offline) }
    } below: {
      Text("Any MCP server on the internet: a URL and, if it needs one, a key.").font(.callout).foregroundStyle(SecretsBadge.quietText)
        .fixedSize(horizontal: false, vertical: true).contrastProbe("custom blurb")
      if model.known, more?.customAvailable != true {
        // Why not, in the server's words; a server without More connectors says nothing, so the app does.
        Text(more?.customWhy.isEmpty == false ? more!.customWhy : String(localized: "Your server does not take MCP servers of your own yet."))
          .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("custom why")
      }
    }
  }
}

// MARK: - A connector's sheet

/// A connector's form, from what the server says: what it adds and reads, its steps, the page the values come from,
/// one input per field (secure for a secret, checked as he types), Connect. A connector that asks for more (Garmin's
/// emailed code) shows its new fields; connected, the sheet closes.
public struct MoreConnectorSheet: View {
  let id: String
  let model: ConnectionsModel
  let close: () -> Void
  @State private var entry = ConnectorEntry()
  /// A Connect went out from this sheet: a failure is its answer.
  @State private var sent = false

  public init(id: String, model: ConnectionsModel, close: @escaping () -> Void) { self.id = id; self.model = model; self.close = close }

  public var body: some View {
    let c = model.connector(id)
    let fields = c?.fields ?? []
    let working = model.working.contains(ConnectionsModel.moreKey(id))
    SecretsSheet(title: String(localized: "Connect \(c?.title ?? id)"), width: 480, action: String(localized: "Connect"),
                 canAct: entry.ready(fields) && !working, act: { send(fields) }, close: finish) {
      if let c {
        if !c.blurb.isEmpty { Text(c.blurb).fixedSize(horizontal: false, vertical: true).contrastProbe("form blurb") }
        if !c.reads.isEmpty {
          Text(c.reads).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("form reads")
        }
        if c.state == .waiting {
          // What it asks for now (the code Garmin emailed), in the server's words.
          if !c.detail.isEmpty { Text(c.detail).fixedSize(horizontal: false, vertical: true).contrastProbe("form waiting") }
        } else {
          if !c.steps.isEmpty { ConnectSteps(steps: c.steps, probe: "form step") }
          if let link = c.link {
            HStack {
              Button { Platform.open(link.url) } label: { Label(link.title, systemImage: "arrow.up.forward.app") }
                .help(link.url.absoluteString)
              Spacer()
            }
          }
        }
        VStack(alignment: .leading, spacing: 10) {
          ForEach(fields) { f in field(f) }
        }
        .padding(.top, 2)
        if working {
          HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Connecting…").foregroundStyle(SecretsBadge.quietText) }.font(.callout)
        } else if c.state == .failed, !c.detail.isEmpty, sent || MoreConnectorRow.showsDetail(c) {
          Text(c.detail).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .contrastProbe("form failed")
        }
        if let e = model.errors[ConnectionsModel.moreKey(id)] {
          Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .contrastProbe("form error")
        }
      } else {
        Text("This connector is not on your server any more.").foregroundStyle(SecretsBadge.quietText)
      }
    }
    // What he typed does not outlive the sheet; a connector still waiting starts over next time.
    .onDisappear { entry.clear(); model.forgetAnswer(id) }
  }

  @ViewBuilder private func field(_ f: MoreConnector.Field) -> some View {
    let typed = Binding(get: { entry[f.name] }, set: { entry[f.name] = $0 })
    let verdict = f.check(entry[f.name])
    let wrong = verdict == .mismatch || verdict == .unusable
    VStack(alignment: .leading, spacing: 4) {
      Text(f.label).font(.callout).contrastProbe("field \(f.name) label")
      Group {
        if f.secret {
          SecureField(f.placeholder.isEmpty ? f.label : f.placeholder, text: typed).textContentType(nil)
        } else {
          TextField(f.placeholder.isEmpty ? f.label : f.placeholder, text: typed)
        }
      }
      .textFieldStyle(.roundedBorder).autocorrectionDisabled()
      if !f.hint.isEmpty || wrong {
        Text(f.hint.isEmpty ? String(localized: "This does not look right.") : f.hint).font(.caption)
          .foregroundStyle(wrong ? SecretsBadge.warnText : SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("field \(f.name) hint")
      }
    }
  }

  private func send(_ fields: [MoreConnector.Field]) {
    // Handed over once; the form (a token, a password) is empty from here on.
    let values = entry.take(fields)
    sent = true
    Task {
      if let c = await model.connectMore(id, values: values), c.state == .connected { finish() }
    }
  }

  private func finish() {
    entry.clear()
    close()
  }
}

// MARK: - His own MCP server

/// His own MCP server on the internet: a name, its address and, when it needs one, the header and key it takes. The
/// server connects to it and lists its tools before it adds it (up to about half a minute).
public struct CustomServerSheet: View {
  let model: ConnectionsModel
  let close: () -> Void
  @State private var name = ""
  @State private var url = ""
  @State private var header = CustomServer.defaultHeader
  @State private var value = SecretEntry()

  public init(model: ConnectionsModel, close: @escaping () -> Void) { self.model = model; self.close = close }

  public var body: some View {
    let adding = model.working.contains(ConnectionsModel.customKey)
    let urlOK = CustomServer.validURL(url), headerOK = CustomServer.validHeader(header)
    SecretsSheet(title: String(localized: "Add Your Own MCP Server"), width: 480, action: String(localized: "Add"),
                 canAct: CustomServer.validName(name) && urlOK && headerOK && !adding, act: add, close: finish) {
      Text("Any MCP server on the internet: a URL and, if it needs one, a key.").fixedSize(horizontal: false, vertical: true)
        .contrastProbe("custom intro")
      labelled(String(localized: "Name")) {
        TextField(String(localized: "e.g. Linear"), text: $name)
      }
      labelled(String(localized: "Server URL")) {
        TextField(text: $url, prompt: Text(verbatim: "https://…/mcp")) { Text("Server URL") }
      }
      if !url.isEmpty && !urlOK {
        Text("An https:// address, as the server's page gives it.").font(.caption).foregroundStyle(SecretsBadge.warnText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("custom url hint")
      }
      HStack(alignment: .top, spacing: 10) {
        labelled(String(localized: "Header")) {
          TextField(text: $header, prompt: Text(verbatim: CustomServer.defaultHeader)) { Text("Header") }
        }
        .frame(width: 150)
        labelled(String(localized: "Value")) {
          SecureField(text: $value.value, prompt: Text("Bearer … (optional)")) { Text("Value") }.textContentType(nil)
        }
      }
      Text("Kept on your server; never shown again and never given to the assistant.").font(.caption).foregroundStyle(SecretsBadge.quietText)
        .fixedSize(horizontal: false, vertical: true).contrastProbe("custom kept")
      Label("The assistant can read everything this server returns, and the server sees what the assistant sends it. Add only servers you trust.",
            systemImage: "hand.raised")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("custom trust")
      if adding {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Checking the server… This can take up to two minutes.").foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
      }
      if let e = model.errors[ConnectionsModel.customKey] {
        Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          .contrastProbe("custom error")
      }
    }
    .onDisappear { value.clear() }
  }

  private func labelled(_ title: String, @ViewBuilder _ field: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.callout)
      field().textFieldStyle(.roundedBorder).autocorrectionDisabled()
    }
  }

  private func add() {
    let h = header.trimmingCharacters(in: .whitespaces)
    // Sent once and emptied: a refusal means typing it again, never a copy kept here.
    let v = h.isEmpty ? "" : value.value.trimmingCharacters(in: .whitespacesAndNewlines)
    value.clear()
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines), u = url.trimmingCharacters(in: .whitespacesAndNewlines)
    Task { if await model.addCustom(name: n, url: u, header: h, value: v) != nil { finish() } }
  }

  private func finish() {
    value.clear()
    close()
  }
}
