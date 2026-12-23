import SwiftUI
import SuslikKit

// feature: connect.list
/// More connectors (SuslikKit ConnectMore.swift, ConnectorApproval.swift): Settings ▸ Connections' "Your Connectors"
/// (the ones he connected, his own, the proposals waiting for his approval and his own MCP servers), the catalog
/// "+ Add a Service" opens there and from the first run's step (Built In, Services, Your Own), a connector's sheet drawn
/// from what the server says (its ways to sign in in order: the service's page, a pasted token, a form; so a new
/// connector needs no new app) with its "Add to memory" switch, and the sheet for his own MCP server. The approval
/// sheet is ConnectionsApproval.swift.
///
/// Built from the shared pieces only (ConnectorRowLayout, SecretsBadge for every state, SecretsSheet for every sheet),
/// like the rest of Connections (ConnectionsGuardTests). A value typed into a secret field is sent once and emptied.

extension EnvironmentValues {
  /// Opens where this device's own MCP servers are set up (the Mac: Settings ▸ Tools); nil where there are none: the
  /// catalog leaves the row out.
  @Entry public var openLocalTools: (() -> Void)? = nil
  /// Opens a new chat with these words in its composer (the Mac: a new chat in the main window); nil where there is
  /// no such way: the catalog leaves "Ask Suslik" out.
  @Entry public var askSuslik: ((String) -> Void)? = nil
  /// Opens a chat the server has just made, as the chat list opens one (the Mac: the main window; the iPhone: the
  /// Chats tab); nil where there is no such way: Your Add-ons leaves "Add Your Add-on" out.
  @Entry public var openChat: ((Int64) -> Void)? = nil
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
  /// A connector proposed for his approval, by id.
  case proposal(String)

  var id: String {
    switch self {
    case .connector(let id): "connector." + id
    case .custom: "custom"
    case .connection(let s): "connection." + s.rawValue
    case .google: "google"
    case .catalog: "catalog"
    case .proposal(let id): "proposal." + id
    }
  }
}

/// Every sheet of More connectors, as the catalog, the section and the first run's step open them.
struct MoreSheetContent: View {
  let sheet: MoreSheet
  let model: ConnectionsModel
  /// What this sheet is in closes too before a key opens in Settings (the catalog over the page), so the key's page
  /// is what shows; nil when it is in nothing.
  var leave: (() -> Void)? = nil
  let close: () -> Void

  var body: some View {
    switch sheet {
    // feature: connect.extensions
    // A catalogue extension the server lists is drawn by its kinds; an older server's connector (and his own) by its form.
    case .connector(let id):
      if id == AIAccount.controlID { AIAccountSettings(backend: model.backend, close: close) }
      else if model.catalogExtension(id) != nil { ExtensionSheet(id: id, model: model, leave: leave, close: close) } else { MoreConnectorSheet(id: id, model: model, close: close) }
    case .custom: CustomServerSheet(model: model, close: close)
    case .connection(let s): ConnectSheetContent(kind: s, model: model, close: close)
    case .google(let start): GoogleSetupSheet(connections: model, start: start) { _ in close(); Task { await model.load() } }
    case .catalog: ConnectorCatalogSheet(model: model, close: close)
    case .proposal(let id): ConnectorApprovalSheet(id: id, model: model, close: close)
    }
  }
}

// MARK: - Settings ▸ Connections

/// "Your Connectors": the connectors he connected (each account with Disconnect), his own, the ones proposed and waiting
/// for his approval (Review…), his own MCP servers (Remove), and last "+ Add a Service".
struct MoreConnectorsSection: View {
  let model: ConnectionsModel
  let more: MoreConnections
  @State private var sheet: MoreSheet?

  /// What the catalog has, in one line (here and on the first run's step).
  /// (The first three catalogue services by their descriptions' titles, the server's list first.)
  static var blurb: String {
    let names = (Extensions.described?.extensions ?? []).filter { !$0.custom && !$0.title.isEmpty }.prefix(3).map(\.title)
    return names.isEmpty ? String(localized: "Your own MCP server and more.")
      : String(localized: "\(names.joined(separator: ", ")), your own MCP server and more.")
  }

  var body: some View {
    Section {
      // feature: connect.extensions
      // A catalogue extension the server lists is the same row as in Add a Service; his own and an older server's
      // connectors keep theirs.
      // Every one in use is listed (YourConnectorRow): an extension still feeding memory while off too, with its
      // memory's words, as the old row said them.
      ForEach(model.list?.yourConnectors(more) ?? more.touched.map(YourConnectorRow.old)) { row in
        switch row {
        case .ext(let e): ExtensionRow(ext: e, model: model, open: { sheet = .connector(e.id) }, withMemory: true)
        case .old(let c): MoreConnectorRow(connector: c, model: model, open: { sheet = .connector(c.id) })
        }
      }
      // An add-on's proposal waits with his add-ons (AddonsSection).
      ForEach(more.proposals.filter { !$0.addon }) { p in ConnectorProposalRow(proposal: p, model: model, open: { sheet = .proposal(p.id) }) }
      ForEach(more.custom) { s in CustomServerRow(server: s, model: model) }
      NoteWithAction {
        Text(Self.blurb).font(.callout).foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("more blurb")
      } action: {
        Button { sheet = .catalog } label: { Label("Add a Service…", systemImage: "plus") }
      }
      .sheet(item: $sheet) { s in MoreSheetContent(sheet: s, model: model) { sheet = nil } }
    } header: {
      Text("Your Connectors")
    } footer: {
      Text("What each one can read is in its sheet.")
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
    ConnectorRowLayout(symbol: Self.symbol(c.id, from: model.list?.extensions), title: c.title, badge: model.known ? Self.badge(c) : ConnectionRow.checking, probe: c.id) {
      if working {
        ProgressView().controlSize(.small)
      } else if c.connectable || c.source != nil || c.restartable {
        // A framework connector's sheet has its memory switch, last fetch and Disconnect even when connected.
        Button(Self.action(c)) { open() }.disabled(!model.known || model.offline)
      }
    } below: {
      if !c.blurb.isEmpty {
        Text(PlainText.flow(c.blurb)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("\(c.id) blurb")
      }
      if model.known, c.state == .connected, let m = c.memory {
        Text(ConnectorMemorySwitch.words(m, state: ConnectorMemorySwitch.state(MemoryOverview.sourceId(connector: c.id, setup: MemorySourceStates.current))))
          .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("\(c.id) memory")
      }
      if Self.showsDetail(c) {
        Text(PlainText.flow(c.detail)).font(.callout).foregroundStyle(c.state == .failed ? SecretsBadge.badText : Color.primary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("\(c.id) detail")
      }
      ForEach(c.accounts) { a in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(a.name).font(.callout).textSelection(.enabled).contrastProbe("\(c.id) account")
          Button("Disconnect…") { disconnecting = a }.controlSize(.small).disabled(working || model.offline)
        }
      }
      // Sign in with the service's page needs his own application's keys: the sheet says how, the row opens them.
      if model.known, c.auth.isEmpty { NeededKeyButtons(keys: c.needsKeys, before: before) }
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

  /// Its symbol: its extension's (the description's icon), from the server's list or the catalogue this app ships;
  /// a puzzle piece for one that has none (his own, a proposal).
  static func symbol(_ id: String, from x: Extensions? = nil) -> String {
    ExtensionRow.symbol(x?[id] ?? Extensions.described(id))
  }

  static func badge(_ c: MoreConnector) -> (text: String, tone: SecretsBadge.Tone) {
    if c.off { return (String(localized: "Off"), .off) }
    if c.needsSignin { return (String(localized: "Sign in again"), .warn) }
    return switch c.state {
    case .connected: (String(localized: "Connected"), .good)
    case .waiting: (String(localized: "Waiting for you"), .warn)
    case .failed: (String(localized: "Failed"), .bad)
    case .unavailable: (String(localized: "Unavailable"), .off)
    case .off: c.needsKeys.isEmpty ? (String(localized: "Not connected"), .off) : (String(localized: "Needs a key"), .warn)
    }
  }

  /// The badge's word in English, as the server would say it.
  static func englishBadge(_ c: MoreConnector) -> String {
    if c.off { return "Off" }
    if c.needsSignin { return "Sign in again" }
    return switch c.state {
    case .connected: "Connected"
    case .waiting: "Waiting for you"
    case .failed: "Failed"
    case .unavailable: "Unavailable"
    case .off: c.needsKeys.isEmpty ? "Not connected" : "Needs a key"
    }
  }

  static func action(_ c: MoreConnector) -> String {
    // One of his own modules: nothing to connect; its sheet has Restart, said here when it stopped answering.
    if c.restartable { return c.state == .failed ? String(localized: "Restart…") : String(localized: "Details…") }
    if c.needsSignin && !c.off { return String(localized: "Sign In Again…") }
    return switch c.state {
    case .waiting: String(localized: "Continue…")
    case .failed: String(localized: "Try Again…")
    case .connected: c.multiple ? String(localized: "Add Account…") : String(localized: "Details…")
    default: c.off ? String(localized: "Details…") : String(localized: "Connect…")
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
        Text(PlainText.flow(s.detail)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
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

/// A connector proposed for his approval: waiting for him, with Review… (the approval sheet).
struct ConnectorProposalRow: View {
  let proposal: ConnectorProposal.Pending
  let model: ConnectionsModel
  let open: () -> Void

  var body: some View {
    let p = proposal
    ConnectorRowLayout(symbol: MoreConnectorRow.symbol(p.id, from: model.list?.extensions), title: p.title, badge: (String(localized: "Waiting for approval"), .warn),
                       probe: "proposal \(p.id)") {
      Button("Review…") { open() }.disabled(!model.known || model.offline)
    } below: {
      Text(p.state == .update ? String(localized: "An update: the version running now stays until you approve it.")
           : String(localized: "Nothing of it runs until you approve it."))
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("proposal \(p.id) note")
    }
  }
}

// MARK: - The catalog

/// "+ Add a Service": Built In (the connections not in the first run's step: the Telegram bot, meeting notes, Tailscale,
/// each with its own sheet or switch), Services (every catalog connector the server offers), Your Own (his own
/// connectors, his own MCP server, "Ask Suslik to connect another service", and the MCP servers on this Mac in Settings ▸
/// Tools).
public struct ConnectorCatalogSheet: View {
  let model: ConnectionsModel
  let close: () -> Void
  @State private var sheet: MoreSheet?
  @Environment(\.openLocalTools) private var openLocalTools
  @Environment(\.askSuslik) private var askSuslik

  public init(model: ConnectionsModel, close: @escaping () -> Void) { self.model = model; self.close = close }

  /// The first run's step has these.
  static let inSetup: Set<String> = ["google", "telegram", "whatsapp"]

  /// What "Ask Suslik" starts the new chat with.
  static var starter: String { String(localized: "Please connect a service that is not in the catalog for me: ") }

  public var body: some View {
    SecretsSheet(title: String(localized: "Add a Service"), width: 580, close: close) {
      ConnectOfflineNote(model: model, text: ConnectSources.offline)
      // The Mac's sheet scrolls its list; the iPhone's sheet scrolls already, and a scroller in it got the height it
      // asked for (the services past the first were cut off, the rest of the sheet blank).
      MacSheetScroll(minHeight: 320, idealHeight: Self.height, maxHeight: 900) {
        VStack(alignment: .leading, spacing: 10) {
          let more = model.list?.more
          let others = model.list?.connections.filter { !Self.inSetup.contains($0.id) } ?? []
          if !others.isEmpty {
            ConnectGroupHeader(title: String(localized: "Built In"))
            ForEach(others) { c in
              ConnectionRow(connection: c, model: model, open: { sheet = .connection($0) })
              Divider()
            }
          }
          // feature: connect.extensions
          // The server's extensions, in its order, one row each (an older server's: its connectors).
          if let services = model.services {
            if !services.isEmpty {
              ConnectGroupHeader(title: String(localized: "Services")).padding(.top, others.isEmpty ? 0 : 8)
              ForEach(services) { e in
                ExtensionRow(ext: e, model: model, open: { sheet = .connector(e.id) }, before: close)
                Divider()
              }
            }
          } else if let catalog = more?.catalog, !catalog.isEmpty {
            ConnectGroupHeader(title: String(localized: "Services")).padding(.top, others.isEmpty ? 0 : 8)
            ForEach(catalog) { c in
              MoreConnectorRow(connector: c, model: model, open: { sheet = .connector(c.id) }, before: close)
              Divider()
            }
          }
          ConnectGroupHeader(title: String(localized: "Your Own")).padding(.top, 8)
          ForEach(more?.own ?? []) { c in
            MoreConnectorRow(connector: c, model: model, open: { sheet = .connector(c.id) }, before: close)
            Divider()
          }
          custom
          if let askSuslik {
            Divider()
            ConnectorRowLayout(symbol: "text.bubble", title: String(localized: "Ask Suslik to connect another service"), probe: "ask") {
              Button("New Chat…") { close(); askSuslik(Self.starter) }
            } below: {
              Text("Suslik drafts a connector from the service's documentation; you read what it does and approve it here before it runs.")
                .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("ask blurb")
            }
          }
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
      }
      if let p = model.loadProblem, model.list == nil {
        Text(PlainText.flow(p.message)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
      }
    }
    .sheet(item: $sheet) { s in MoreSheetContent(sheet: s, model: model, leave: close) { sheet = nil } }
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

/// A group's name over its rows, in a sheet (the catalog's Built In, Services and Your Own; the approval sheet's parts),
/// as the Settings form names its sections.
struct ConnectGroupHeader: View {
  let title: String

  var body: some View {
    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
      .accessibilityAddTraits(.isHeader).contrastProbe("group \(title)")
  }
}

// MARK: - A connector's sheet

/// A connector's sheet, from what the server says: what it adds and reads, then one block per way to sign in, in the
/// server's order (the service's page in the browser, a pasted token in a secure field, the connector's form; an older
/// server's connector is its form: steps, link and fields), the "Add to memory" switch, and once connected its last
/// fetch, Disconnect, and for his own connector Turn Off / Turn On and Delete (signed). A connector that asks for more
/// (Garmin's emailed code) shows its new fields; connected through Connect, the sheet closes.
public struct MoreConnectorSheet: View {
  let id: String
  let model: ConnectionsModel
  let close: () -> Void
  @State private var entry = ConnectorEntry()
  /// A Connect went out from this sheet: a failure is its answer.
  @State private var sent = false
  /// Turn On and Delete: signed with this Mac's key.
  @State private var changes: ConnectorChanges
  @State private var macCode = ""
  @State private var disconnecting = false
  @State private var deleting = false
  @State private var restarting = false

  public init(id: String, model: ConnectionsModel, close: @escaping () -> Void) {
    self.id = id; self.model = model; self.close = close
    let demo = model.backend is DemoBackend
    _changes = State(initialValue: ConnectorChanges(secrets: SecretsModel(backend: model.backend, signer: demo ? DemoSigner.shared : MacKeySigner()),
                                                    demoSetUpCode: demo ? DemoSecrets.code : nil))
  }

  /// Signs in (or adds another account) here: not connected yet, asked to sign in again, or another account.
  static func signsIn(_ c: MoreConnector) -> Bool { c.state != .connected || c.needsSignin || c.multiple }

  /// The way Connect sends (the first with something to type, else a keyless one); nil: nothing to send.
  static func sending(_ c: MoreConnector) -> MoreConnector.Auth? {
    guard signsIn(c), c.state != .unavailable else { return nil }
    return c.ways.first { !c.fields(for: $0).isEmpty } ?? c.ways.first { $0.kind == .none }
  }

  public var body: some View {
    let c = model.connector(id)
    let way = c.flatMap(Self.sending)
    let fields = c.map { c in way.map { c.fields(for: $0) } ?? [] } ?? []
    let working = model.working.contains(ConnectionsModel.moreKey(id))
    let setUp = changes.step == .setUpMac
    // One of his own modules, and an add-on, has nothing to connect: its sheet is titled by its name, failed or not.
    let addon = c?.addon
    let connected = c.map { !Self.signsIn($0) || ($0.state == .connected && !$0.needsSignin) || $0.restartable || $0.addon != nil } ?? false
    SecretsSheet(title: setUp ? String(localized: "Set Up This Mac") : connected && c?.multiple != true ? (c?.title ?? id) : String(localized: "Connect \(c?.title ?? id)"),
                 width: 480, action: setUp ? String(localized: "Set Up") : way == nil || addon != nil ? nil : String(localized: "Connect"),
                 canAct: setUp ? macCode.filter(\.isNumber).count == 6 && !changes.working : (fields.isEmpty || entry.ready(fields)) && !working && !model.offline,
                 act: { setUp ? setUpMac() : send(fields) }, closeTitle: setUp ? String(localized: "Cancel") : nil, close: finish) {
      if setUp {
        MacSetUpStep(intro: addon != nil
                       ? String(localized: "Resuming, rolling back or removing an add-on changes your server, which only a Mac you set up can do. Set this one up once: type the 6-digit code from your authenticator app.")
                       : String(localized: "Turning on or deleting a connector of your own changes your server, which only a Mac you set up can do. Set this one up once: type the 6-digit code from your authenticator app."),
                     code: $macCode, working: changes.working, problem: changes.problem.map(ConnectorApprovalSheet.words))
      } else if let c, let addon {
        // feature: connect.list
        // One of his add-ons: its own part (ConnectionsAddons.swift).
        AddonDetails(connector: c, addon: addon, model: model, changes: changes, finish: finish)
      } else if let c {
        if !c.blurb.isEmpty { Text(PlainText.flow(c.blurb)).fixedSize(horizontal: false, vertical: true).contrastProbe("form blurb") }
        if !c.reads.isEmpty {
          Text(c.reads).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("form reads")
        }
        if c.state == .waiting {
          // What it asks for now (the code Garmin emailed), in the server's words.
          if !c.detail.isEmpty { Text(PlainText.flow(c.detail)).fixedSize(horizontal: false, vertical: true).contrastProbe("form waiting") }
          fieldList(c.fields)
        } else if Self.signsIn(c) {
          if c.needsSignin, !c.detail.isEmpty {
            Text(PlainText.flow(c.detail)).font(.callout).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true).contrastProbe("form signed out")
          }
          if c.auth.isEmpty { legacy(c) } else { ways(c) }
        } else {
          status(c)
        }
        // feature: connect.modules
        if !c.switches.isEmpty {
          Divider()
          ForEach(c.switches) { st in
            ConnectorSwitchRow(title: st.label, caption: nil, isOn: st.on, working: model.working.contains(ConnectionsModel.switchKey(id)),
                               disabled: model.offline, probe: "form switch") { on in
              Task { await model.setSwitch(id, key: st.key, on: on) }
            }
          }
          if let e = model.errors[ConnectionsModel.switchKey(id)] {
            Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          }
        }
        if let m = c.memory, c.state != .unavailable {
          Divider()
          ConnectorMemorySwitch(memory: m, state: ConnectorMemorySwitch.state(MemoryOverview.sourceId(connector: id, setup: MemorySourceStates.current)),
                                working: model.working.contains(ConnectionsModel.memoryKey(id)), probe: "form memory") { on in
            Task { await model.setMemory(id, on: on) }
          }
          if let e = model.errors[ConnectionsModel.memoryKey(id)] {
            Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          }
        }
        if c.source == .custom { own(c) }
        // feature: connect.extensions
        if c.restartable { restart(c) }
        // One of his own modules: its resources, history and the fixes waiting for him (module doctor).
        if let care = c.care { ModuleCareSections(care: care, before: finish) }
        if working {
          HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Connecting…").foregroundStyle(SecretsBadge.quietText) }.font(.callout)
        } else if c.state == .failed, !c.restartable, !c.detail.isEmpty, sent || MoreConnectorRow.showsDetail(c) {
          Text(PlainText.flow(c.detail)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .contrastProbe("form failed")
        }
        if let e = model.errors[ConnectionsModel.moreKey(id)] {
          Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .contrastProbe("form error")
        }
        if let p = changes.problem {
          Text(ConnectorApprovalSheet.words(p)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
        }
      } else {
        Text("This connector is not on your server any more.").foregroundStyle(SecretsBadge.quietText)
      }
    }
    // Signed in through the browser: the server's callback connected it, and the sheet's work is done.
    .onChange(of: model.browsing[id] == nil) { _, done in
      if done, let c = model.connector(id), c.state == .connected, !c.needsSignin { finish() }
    }
    .confirmationDialog(Text("Disconnect \(c?.title ?? id)?"), isPresented: $disconnecting) {
      Button("Disconnect", role: .destructive) { Task { await model.disconnectMore(id, account: nil) } }
    } message: {
      Text("Suslik stops reading it. What it already remembers stays. You can connect it again anytime.")
    }
    .confirmationDialog(Text("Restart \(c?.title ?? id)?"), isPresented: $restarting) {
      Button("Restart") { Task { await model.restart(id) } }
    } message: {
      Text("It is back within a minute; nothing is lost.")
    }
    .confirmationDialog(Text("Delete \(c?.title ?? id)?"), isPresented: $deleting) {
      if let c {
        Button("Delete and Keep Its Memory", role: .destructive) { delete(c, forget: false) }
        Button("Delete and Forget Its Memory", role: .destructive) { delete(c, forget: true) }
      }
    } message: {
      Text("It stops fetching and its keys are deleted from your server. What it put into memory stays unless you choose to forget it.")
    }
    // What he typed does not outlive the sheet; a connector still waiting starts over next time.
    .onDisappear { entry.clear(); macCode = ""; changes.close(); model.forgetAnswer(id) }
  }

  /// An older server's connector (no `auth`): its steps, the page its values come from, its fields.
  @ViewBuilder private func legacy(_ c: MoreConnector) -> some View {
    if !c.steps.isEmpty { ConnectSteps(steps: c.steps, probe: "form step") }
    if let link = c.link {
      HStack {
        Button { Platform.open(link.url) } label: { Label(link.title, systemImage: "arrow.up.forward.app") }
          .help(link.url.absoluteString)
        Spacer()
      }
    }
    fieldList(c.fields)
  }

  /// One block per way to sign in, in the server's order, "or" between them.
  @ViewBuilder private func ways(_ c: MoreConnector) -> some View {
    ForEach(Array(c.ways.enumerated()), id: \.element.id) { i, way in
      if i > 0 {
        HStack(spacing: 8) {
          VStack { Divider() }
          Text("or").font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("form or")
          VStack { Divider() }
        }
      }
      switch way.kind {
      case .oauth2: signInPage(c, way)
      case .token:
        VStack(alignment: .leading, spacing: 6) {
          Text(way.label.isEmpty ? String(localized: "Use a token") : way.label).font(.callout.weight(.medium)).contrastProbe("form token title")
          if let f = way.field { field(f, labelled: false) }
        }
      case .form:
        VStack(alignment: .leading, spacing: 10) {
          if !way.label.isEmpty { Text(way.label).font(.callout.weight(.medium)).contrastProbe("form form title") }
          fieldList(c.fields)
        }
      case .none:
        Text(way.label.isEmpty ? String(localized: "Needs no sign-in.") : way.label).font(.callout).foregroundStyle(SecretsBadge.quietText)
          .contrastProbe("form none")
      }
    }
  }

  /// The service's own sign-in page, in the browser. Without his own application's keys yet: how to get them, and the
  /// buttons that open where they are set.
  @ViewBuilder private func signInPage(_ c: MoreConnector, _ way: MoreConnector.Auth) -> some View {
    let browsing = model.browsing[id] != nil
    VStack(alignment: .leading, spacing: 8) {
      if !c.needsKeys.isEmpty {
        if !c.steps.isEmpty { ConnectSteps(steps: c.steps, probe: "form step") }
        NeededKeyButtons(keys: c.needsKeys, before: finish)
      }
      Button {
        let demo = model.backend is DemoBackend
        Task { await model.signInPage(id) { u in if !demo { Platform.open(u) } } }
      } label: {
        Label(way.label.isEmpty ? String(localized: "Sign In with \(c.title)") : way.label, systemImage: "arrow.up.forward.app")
      }
      .disabled(!c.needsKeys.isEmpty || browsing || model.offline || model.working.contains(ConnectionsModel.moreKey(id)))
      if browsing {
        ConnectWorking(text: String(localized: "Finish signing in in your browser. This sheet closes once \(c.title) has said yes."))
      }
    }
  }

  /// Connected: its state in the server's words, its accounts, its last fetch, Disconnect.
  @ViewBuilder private func status(_ c: MoreConnector) -> some View {
    let b = MoreConnectorRow.badge(c)
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      SecretsBadge(text: b.text, tone: b.tone, probe: "form badge")
      if MoreConnectorRow.showsDetail(c) {
        Text(PlainText.flow(c.detail)).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("form detail")
      }
      Spacer(minLength: 8)
      // Each account of an older connector has its own Disconnect in Settings ▸ Connections; a framework one is one.
      // A row of switches only (Gmail and Calendar for the assistant) has nothing to disconnect.
      if c.source == .catalog, c.switches.isEmpty || !c.accounts.isEmpty { Button("Disconnect…") { disconnecting = true }.disabled(model.offline) }
    }
    if let r = c.lastRun {
      Text(Self.lastRun(r)).font(.callout).foregroundStyle(r.end.words)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("form last run")
    }
  }

  /// One of his own modules: the server's sentence when it stopped answering, with Restart beside it (after his yes);
  /// "Restarting…" while the server restarts it, then what came of it.
  @ViewBuilder private func restart(_ c: MoreConnector) -> some View {
    let key = ConnectionsModel.restartKey(id)
    let going = model.working.contains(key)
    let failed = c.state == .failed
    Divider()
    HStack(alignment: .center, spacing: 8) {
      if going {
        ProgressView().controlSize(.small)
        Text("Restarting…").font(.callout).foregroundStyle(SecretsBadge.quietText).contrastProbe("form restarting")
      } else if model.errors[key] == nil, let n = model.notes[key] {
        SecretsBadge(text: n, tone: .good, probe: "form restart done")
      } else if failed {
        SecretsBadge(text: String(localized: "Not answering"), tone: .bad, probe: "form restart badge")
      } else {
        Text("Restart it if it stops answering.").font(.callout).foregroundStyle(SecretsBadge.quietText).contrastProbe("form restart hint")
      }
      Spacer(minLength: 8)
      if failed {
        Button("Restart") { restarting = true }.buttonStyle(.borderedProminent).disabled(going || model.offline)
      } else {
        Button("Restart…") { restarting = true }.disabled(going || model.offline)
      }
    }
    if let e = model.errors[key] {
      Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .contrastProbe("form restart error")
    } else if failed, !going, !c.detail.isEmpty {
      // The server's reason, plainly, under the badge: it gave up restarting it by itself.
      Text(PlainText.flow(c.detail)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .contrastProbe("form restart why")
    }
  }

  /// His own connector: what it does (the server's summary), Turn Off (unsigned) or Turn On (signed), Delete (signed).
  @ViewBuilder private func own(_ c: MoreConnector) -> some View {
    if let s = c.summary, !s.isEmpty {
      Divider()
      ConnectorSummaryView(summary: s, probe: "form summary")
    }
    HStack(spacing: 8) {
      if c.off {
        Button("Turn On…") { Task { if await changes.send(ConnectorChanges.turnOn(c)) { await model.load() } } }
      } else {
        Button("Turn Off") { Task { await model.switchOff(id) } }
      }
      Spacer()
      Button("Delete…", role: .destructive) { deleting = true }
    }
    .disabled(changes.working || model.offline)
  }

  /// "Last fetch 2 hours ago: 3 requests to api.ouraring.com · added 12 items"; one that did only part of its work, was
  /// skipped or failed says so, and why (RunEnd: an older server's `ok` is done or failed).
  static func lastRun(_ r: MoreConnector.Run) -> String {
    guard let at = r.at else { return r.message }
    let w = When.relative(at)
    let why = ActionStatus.reason(r.end.reason)
    switch r.end.state {
    case .done:
      let what = [r.message.isEmpty ? nil : r.message, r.end.resultWords].compactMap { $0 }.joined(separator: " · ")
      return what.isEmpty ? String(localized: "Last fetch \(w)") : String(localized: "Last fetch \(w): \(what)")
    case .partial:
      if let did = r.end.resultWords { return String(localized: "Last fetch \(w) did only part of its work (\(did)): \(why)") }
      return String(localized: "Last fetch \(w) did only part of its work: \(why)")
    case .skipped: return String(localized: "Last fetch \(w) was skipped: \(why)")
    case .failed: return String(localized: "Last fetch \(w) failed: \(why)")
    }
  }

  @ViewBuilder private func fieldList(_ fields: [MoreConnector.Field]) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(fields) { f in field(f) }
    }
    .padding(.top, 2)
  }

  private func field(_ f: MoreConnector.Field, labelled: Bool = true) -> some View { ConnectorFieldRow(field: f, entry: entry, labelled: labelled) }

  private func send(_ fields: [MoreConnector.Field]) {
    // Handed over once; the form (a token, a password) is empty from here on.
    let values = entry.take(fields)
    sent = true
    Task {
      if let c = await model.connectMore(id, values: values), c.state == .connected { finish() }
    }
  }

  private func setUpMac() {
    let code = macCode.filter(\.isNumber)
    macCode = ""
    Task { if await changes.setUpMac(code: code, name: Platform.deviceName) { await model.load() } }
  }

  private func delete(_ c: MoreConnector, forget: Bool) {
    Task {
      if await changes.send(ConnectorChanges.delete(c, forget: forget)) {
        await model.load()
        finish()
      }
    }
  }

  private func finish() {
    entry.clear()
    close()
  }
}

// feature: connect.modules
/// One on/off switch in a connector's sheet, the same for every switch there: its memory and the settings the server
/// declares as switches (Gmail and Calendar for the assistant: send drafts, invite guests, read mail).
public struct ConnectorSwitchRow: View {
  public let title: String
  public let caption: String?
  public let isOn: Bool
  public var working: Bool
  public var disabled: Bool
  public var probe: String
  public let set: (Bool) -> Void

  public init(title: String, caption: String?, isOn: Bool, working: Bool = false, disabled: Bool = false, probe: String, set: @escaping (Bool) -> Void) {
    self.title = title; self.caption = caption; self.isOn = isOn; self.working = working; self.disabled = disabled; self.probe = probe; self.set = set
  }

  public var body: some View {
    HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).fixedSize(horizontal: false, vertical: true).contrastProbe("\(probe) title")
        if let caption {
          Text(verbatim: caption).font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("\(probe) caption")
        }
      }
      Spacer(minLength: 8)
      if working { ProgressView().controlSize(.small) }
      Toggle(title, isOn: Binding(get: { isOn }, set: set)).labelsHidden().toggleStyle(.switch).disabled(working || disabled)
    }
  }
}

/// One field of a connector's or an extension's form, as the server describes it: its label, a secure field for a
/// secret (what is typed lives in [entry] only, which the sheet empties once it is sent and when it goes away), its hint,
/// and "This does not look right." while it does not match its pattern.
struct ConnectorFieldRow: View {
  let field: MoreConnector.Field
  let entry: ConnectorEntry
  var labelled = true

  var body: some View {
    let f = field
    let typed = Binding(get: { entry[f.name] }, set: { entry[f.name] = $0 })
    let verdict = f.check(entry[f.name])
    let wrong = verdict == .mismatch || verdict == .unusable
    VStack(alignment: .leading, spacing: 4) {
      if labelled { Text(f.label).font(.callout).contrastProbe("field \(f.name) label") }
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
}

/// "Add to memory": a connector's memory switch in its sheet. Off by default: nothing it fetched goes into memory, or is
/// spent on, until he turns it on. (On the Memory page a connector is a row like the other sources: ConnectorMemoryText.)
public struct ConnectorMemorySwitch: View {
  public let memory: MoreConnector.Memory
  /// Its memory source's state (the one every screen reads), when the sources list has it.
  public var state: SourceState?
  public var working: Bool
  public var probe: String
  public let set: (Bool) -> Void

  public init(memory: MoreConnector.Memory, state: SourceState? = nil, working: Bool = false, probe: String, set: @escaping (Bool) -> Void) {
    self.memory = memory; self.state = state; self.working = working; self.probe = probe; self.set = set
  }

  /// [source]'s state as the Memory page last read it (MemorySourceStates).
  @MainActor public static func state(_ source: String?) -> SourceState? {
    source.flatMap { MemorySourceStates.current?[$0]?.state }
  }

  public var body: some View {
    ConnectorSwitchRow(title: String(localized: "Add to memory"), caption: Self.words(memory, state: working ? nil : state),
                       isOn: working ? memory.on : state?.on ?? memory.on, working: working, probe: probe, set: set)
  }

  /// What its memory holds, or what waits for it: its state's words ("Up to date · 412 days") when there is one, an
  /// older server's connector copy otherwise.
  public static func words(_ m: MoreConnector.Memory, state: SourceState? = nil) -> String {
    if let st = state, st.on != false {
      return [HealthWords.badge(st, reading: nil, unconnected: nil).text, HealthWords.count(st)].compactMap { $0 }.joined(separator: " · ")
    }
    if m.on, state == nil {
      return m.episodes > 0 ? String(localized: "\(m.episodes) days in memory") : String(localized: "On: what it fetches goes into memory.")
    }
    return m.ready > 0 ? String(localized: "Off: \(m.ready) entries are fetched and ready to import. Nothing is imported, or spent, until you turn it on.")
      : String(localized: "Off: nothing is imported, or spent, until you turn it on.")
  }
}

/// A connector's line on the Memory page (a row like the other sources'): what is imported of what it fetched.
public enum ConnectorMemoryText {
  /// "412 of 1 240 days imported" while there is more to import, "1 240 days ready" while it is off.
  public static func progress(_ m: MoreConnector.Memory, import p: MemoryImport.Source? = nil) -> String {
    if m.on, let p, p.total > 0 { return String(localized: "\(p.done) of \(p.total) days imported") }
    if m.on { return m.ready > 0 ? String(localized: "\(m.episodes) of \(m.episodes + m.ready) days imported")
                : m.episodes > 0 ? String(localized: "\(m.episodes) days imported") : String(localized: "Nothing fetched yet: waiting for its first run") }
    if m.ready > 0 { return String(localized: "\(m.ready) days ready") }
    return m.episodes > 0 ? String(localized: "\(m.episodes) days imported") : String(localized: "Nothing is imported, or spent, until you import it.")
  }

  /// The confirmation before the first import.
  public static func confirm(_ m: MoreConnector.Memory) -> String {
    m.ready > 0 ? String(localized: "\(m.ready) days are fetched and ready. Importing them uses your import cap; nothing is spent until you import.")
      : String(localized: "What it fetches will go into memory, within your import cap. Nothing is spent until you import.")
  }
}

// MARK: - His own MCP server

// feature: connect.custom_mcp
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

/// A sheet's content that scrolls in a scroller of its own on the Mac (between these heights, clear of the scroller),
/// and as it is on the iPhone, whose sheet (SecretsSheet) scrolls already.
struct MacSheetScroll<Content: View>: View {
  let minHeight: CGFloat
  let idealHeight: CGFloat
  let maxHeight: CGFloat
  @ViewBuilder let content: Content

  var body: some View {
    #if os(macOS)
    ScrollView { content.padding(.trailing, 14) }
      .frame(minHeight: minHeight, idealHeight: idealHeight, maxHeight: maxHeight)
    #else
    content
    #endif
  }
}
