import SwiftUI
import SuslikKit

// feature: connect.list
/// Settings ▸ Connections (owner only): the sign-ins and switches a server set up from the setup page needs after the
/// fact, so nobody has to run `./install module …` on the server: Gmail and Calendar, the WhatsApp backup, the Telegram
/// account, the Telegram bot (sign-ins, each in its sheet), meeting notes and Tailscale (switches). The list is read
/// again while the page is open (every 1.5 s while something moves). A key a connection still needs opens in Settings ▸
/// Secrets ▸ API Keys.
///
/// Built from the shared pieces of Settings only (SecretsBadge for every state, SecretsSheet for every sheet, PairQR for
/// the Telegram code, inside the standard grouped Form): ConnectionsGuardTests fails when a page draws its own.
public struct ConnectionsSettings: View {
  @State private var model: ConnectionsModel
  @State private var sheet: ConnectSheet?
  /// A connector's sheet a link asked for (suslik://settings/connector-<id>: the warning that one of his modules stopped
  /// answering links it, with Restart).
  @State private var linked: MoreSheet?
  @Bindable private var google = GoogleSetupRouter.shared
  @Environment(\.openChat) private var openChat

  /// [server]: the last list kept for it on this device is drawn at once (ConnectCache), the server's replaces it.
  public init(backend: Backend, server: String) {
    _model = State(initialValue: ConnectionsModel(backend: backend, cache: ConnectCache(server: server)))
  }

  /// For pictures and tests: a model already loaded.
  public init(model: ConnectionsModel, sheet: ConnectSheet? = nil) {
    _model = State(initialValue: model)
    _sheet = State(initialValue: sheet)
  }

  public var body: some View {
    ScrollViewReader { proxy in
      form
        // A Memory source's sheet asks for its sign-in's row (feature: memory.sources): scrolled to once the list is in.
        .onChange(of: model.list?.connections.map(\.id), initial: true) { _, _ in show(ConnectionFocus.shared.id, proxy) }
        .onChange(of: model.list?.more?.connectors.map(\.id)) { _, _ in show(ConnectionFocus.shared.id, proxy) }
        .onChange(of: model.list?.extensions?.extensions.map(\.id)) { _, _ in show(ConnectionFocus.shared.id, proxy) }
        // WhatsApp's phones come with the server's list (the catalog drawn first has none).
        .onChange(of: model.list?["whatsapp"]?.phones?.count) { _, _ in show(ConnectionFocus.shared.id, proxy) }
        .onChange(of: ConnectionFocus.shared.id) { _, id in show(id, proxy) }
    }
    .task(id: model.round) { await model.poll() }
    .onDisappear { model.stop() }
    .sheet(item: $sheet) { s in ConnectSheetContent(kind: s, model: model) { sheet = nil } }
  }

  private func show(_ id: String?, _ proxy: ScrollViewProxy) {
    // One of the connectors (`more`): its sheet. The rows below may not be drawn yet (a lazy list), so the page opens it.
    if let id, model.list?.more?[id] != nil {
      ConnectionFocus.shared.id = nil
      linked = .connector(id)
      return
    }
    // feature: connect.extensions
    // A catalogue extension the server lists only as an extension (a service shown before it moves): its sheet.
    if let id, model.catalogExtension(id) != nil {
      ConnectionFocus.shared.id = nil
      linked = .connector(id)
      return
    }
    // A proposal waiting for his approval (an add-on's, from the captures): its approval sheet.
    if let id, model.list?.more?.proposal(id) != nil {
      ConnectionFocus.shared.id = nil
      linked = .proposal(id)
      return
    }
    // "Your Add-ons" (the captures): scrolled to.
    if id == Self.addonsAnchor, model.list?.more?.hasAddons == true {
      ConnectionFocus.shared.id = nil
      DispatchQueue.main.async { withAnimation { proxy.scrollTo(Self.addonsAnchor, anchor: .top) } }
      return
    }
    let phones = id == Self.phonesAnchor && model.list?["whatsapp"]?.phones?.isEmpty == false
    guard let id, model.list?[id] != nil || phones else { return }
    ConnectionFocus.shared.id = nil
    DispatchQueue.main.async { withAnimation { proxy.scrollTo(id, anchor: phones ? .top : .center) } }
  }

  /// "Your Add-ons", for ConnectionFocus (the captures open the page there).
  public static let addonsAnchor = "your-addons"

  /// WhatsApp's phones, for ConnectionFocus (the captures open the page there).
  public static let phonesAnchor = "whatsapp-phones"

  private var form: some View {
    Form {
      if model.list != nil, model.loadProblem != nil, model.loadProblem != .unavailable {
        ConnectOfflineNote(model: model, text: String(localized: "Your server can't be reached right now. This is what it said last time."))
      }
      if let list = model.list {
        let signins = list.connections.filter { $0.kind != .toggle }, switches = list.connections.filter { $0.kind == .toggle }
        // "Import my history" first: the one choice of the sources whose chats go into Suslik's memory.
        if list["telegram"] != nil || list["whatsapp"] != nil {
          Section {
            HistoryImportEntry(model: model)
          } header: {
            Text("Your Chat History")
          }
        }
        Section {
          ForEach(signins) { c in ConnectionRow(connection: c, model: model, open: { sheet = $0 }).id(c.id) }
        } header: {
          Text("Accounts")
        } footer: {
          Text("Each sign-in goes straight to your server. This Mac keeps no password, code or token.")
            .font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("accounts footer")
        }
        // feature: connect.whatsapp
        // Each WhatsApp phone: only from a server that lists them (`phones`).
        if let phones = list["whatsapp"]?.phones, !phones.isEmpty { WhatsAppPhonesSection(model: model, phones: phones) }
        Section {
          ForEach(switches) { c in ConnectionRow(connection: c, model: model, open: { sheet = $0 }).id(c.id) }
        } header: {
          Text("On Your Server")
        } footer: {
          Text("Switching one on or off takes up to a few minutes, one at a time; the rest of your assistant keeps working.")
            .font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("switches footer")
        }
        // Slack, Garmin, his own MCP servers…: only from a server that has them (`more`).
        // An extensions-only server (no "more") still lists what is in use.
        // His add-ons, apart from his connectors: only from a server that sends them (`addon`); with "Add Your Add-on"
        // wherever a chat can be opened, also before he has one (feature: addons.create_chat).
        if let more = list.more, more.hasAddons || openChat != nil { AddonsSection(model: model, more: more) }
        if list.more != nil || list.extensions != nil { MoreConnectorsSection(model: model, more: list.more ?? MoreConnections(connectors: [])) }
      } else if let p = model.loadProblem {
        HStack {
          Label(p.message, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText)
          Spacer()
          if p != .unavailable { Button("Try Again") { model.retry() } }
        }
      } else {
        HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(SecretsBadge.quietText) }
      }
    }
    .formStyle(.grouped)
    .sheet(item: $linked) { s in MoreSheetContent(sheet: s, model: model) { linked = nil } }
    // feature: connect.google_setup
    // The guided Google setup, whoever asked for it (this page's Google row, a Data health row, a link, first-run setup).
    .sheet(item: $google.request) { r in
      GoogleSetupSheet(connections: model, start: r.start) { result in
        google.request = nil
        r.done(result)
        Task { await model.load() }
      }
    }
  }
}

// feature: memory.sources
/// The connection Settings ▸ Connections is asked to show (scrolled to), from a Memory source's sheet; the page clears it
/// once it has.
@MainActor @Observable public final class ConnectionFocus {
  public static let shared = ConnectionFocus()
  public var id: String?
}

/// The sheets of the page: one per sign-in, and Import My History. (Google's is the guided setup: GoogleSetupSheet,
/// opened through GoogleSetupRouter from here and from elsewhere.)
public enum ConnectSheet: String, Identifiable {
  case whatsapp, telegram, bot, history
  public var id: String { rawValue }
}

/// One connection: its symbol, title and state, what it does, the server's sentence about it, the accounts it has,
/// the keys it still needs and what can be done (a sign-in's sheet, or a switch).
public struct ConnectionRow: View {
  public let connection: Connection
  public let model: ConnectionsModel
  public let open: (ConnectSheet) -> Void
  /// The Tailscale sign-in page this row opened in the browser (once per sign-in).
  @State private var opened: URL?
  @Environment(\.openSecret) private var openSecret

  private var c: Connection { connection }
  private var login: ConnectLogin? { model.login(c.id) }
  private var active: Bool { login.map { !$0.finished && $0.state != .cancelled } ?? false }

  public var body: some View {
    ConnectorRowLayout(symbol: ConnectionRow.symbol(c.id), title: c.title, badge: model.known ? ConnectionRow.badge(c) : ConnectionRow.checking,
                       probe: c.id, switchRow: c.kind == .toggle) {
      // Nothing to do until the server has said where it stands, or while it can't be reached.
      actions.disabled(!model.known || model.offline)
    } below: {
      if !c.blurb.isEmpty {
        Text(PlainText.flow(c.blurb)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("\(c.id) blurb")
      }
      if ConnectionRow.showsDetail(c) {
        Text(PlainText.flow(c.detail)).font(.callout).foregroundStyle(c.state == .failed ? SecretsBadge.badText : Color.primary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("\(c.id) detail")
      }
      // Telegram, WhatsApp: the history import's state, and the server's words about it.
      if let h = c.history {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text("History:").font(.callout).foregroundStyle(SecretsBadge.quietText).contrastProbe("\(c.id) history label")
          HistoryBadge(history: h, probe: "\(c.id) history")
        }
        // The server's line, unless it only repeats the badge ("Importing").
        if h.state == .failed || h.state == .importing, !h.message.isEmpty, h.message != HistoryBadge.badge(h).text {
          Text(PlainText.flow(h.message)).font(.caption).foregroundStyle(h.state == .failed ? SecretsBadge.badText : SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe("\(c.id) history message")
        }
      }
      if c.id == "google", c.accounts.count > 1 || (c.accounts.count == 1 && !c.detail.contains(c.accounts[0].email)) {
        ForEach(c.accounts) { a in
          Text(a.label.isEmpty ? a.email : a.email.isEmpty ? a.label : "\(a.label) · \(a.email)")
            .font(.caption).foregroundStyle(SecretsBadge.quietText).textSelection(.enabled)
        }
      }
      // A sign-in at work (starting, waiting, Tailscale's page in the browser): its words. A QR code or a password
      // waits for him in its sheet ("Continue…"), not here.
      if active, let login, [.starting, .waiting, .openURL].contains(login.state), c.state != .switching, !login.message.isEmpty {
        ConnectWorking(text: login.message)
      }
      if c.kind == .toggle, let busy = model.list?.busy, busy.id != c.id, !busy.message.isEmpty {
        Text("Can be switched once this is done: \(busy.message)").font(.caption).foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("\(c.id) busy")
      }
      // Google's keys are the guided setup's first step (Set Up…), not keys to find in Secrets.
      NeededKeyButtons(keys: c.id == "google" ? [] : c.needsKeys)
      if let e = model.errors[c.id] {
        Text(e).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
    // feature: connect.modules
    // Tailscale's sign-in page, once the server has it (it may switch the module on first).
    .onChange(of: login?.url) { _, url in openTailscale(url) }
  }

  @ViewBuilder private var actions: some View {
    switch c.kind {
    case .toggle:
      HStack(spacing: 8) {
        // A switch under way, unless the server can't be reached (then it is only the last state known).
        if (c.state == .switching || model.sending.contains(c.id)) && !model.offline { ProgressView().controlSize(.small) }
        if c.id == "tailnet", c.module?.on == true, c.state == .ready || c.state == .failed, !active {
          Button("Sign In…") { Task { if let l = await model.start(c.id) { openTailscale(l.url) } } }
        }
        Toggle(c.title, isOn: Binding(get: { c.module?.on ?? false }, set: { on in Task { await model.setModule(c.id, on: on) } }))
          .labelsHidden().toggleStyle(.switch)
          .disabled(c.module == nil || c.state == .switching || model.sending.contains(c.id)
                    || (c.state == .needsKeys && c.module?.on != true) || (model.list?.busy.map { $0.id != c.id } ?? false))
      }
    case .signin, .token:
      if c.state == .switching && !model.offline {
        ProgressView().controlSize(.small)
      } else if c.id == "google" {
        Button(ConnectionRow.action(c, active: active)) { ConnectionRow.connectGoogle(c) }
      } else if let s = ConnectSheet(rawValue: c.id) {
        Button(ConnectionRow.action(c, active: active)) { open(s) }
          .disabled(c.state == .needsKeys && !active)
      }
    }
  }

  private func openTailscale(_ url: URL?) {
    guard c.id == "tailnet", let url, url != opened, login?.state == .openURL else { return }
    opened = url
    Platform.open(url)
  }

  public init(connection: Connection, model: ConnectionsModel, open: @escaping (ConnectSheet) -> Void) {
    self.connection = connection
    self.model = model
    self.open = open
  }
}

extension ConnectionRow {
  // feature: connect.google
  /// The one way into connecting Google: Settings ▸ Connections' Google row and the first run's "Connect your sources"
  /// both come here. The guided Google setup (his own Cloud project, OAuth client and account linking) plugs in here
  /// when it lands. Until then: a server without the OAuth client yet (`needs_keys`) opens the missing key where it is
  /// set ([openSecret]: the Mac's Settings ▸ Secrets), as the row's Set buttons do; one with it opens the sign-in's sheet.
  /// Google's Connect, from every place that offers it (this page's row, the first run's step): the guided Google setup
  /// (GoogleSetupSheet), which sets the client itself; connected, it opens on linking another account. [present] shows
  /// it where the caller is (a sheet of its own), or nil for GoogleSetupRouter (Settings ▸ Connections).
  // feature: connect.google_setup
  public static func connectGoogle(_ c: Connection?, present: ((GoogleSetup.Step?) -> Void)? = nil) {
    let start: GoogleSetup.Step? = c?.state == .connected ? .link : nil
    if let present { present(start) } else { GoogleSetupRouter.shared.open(start: start) }
  }

  public static func symbol(_ id: String) -> String {
    switch id {
    case "google": "envelope"
    case "whatsapp": "phone.bubble"
    case "telegram": "paperplane"
    case "bot": "bubble.left.and.text.bubble.right"
    case "meetings": "waveform"
    case "tailnet": "network"
    default: "link"
    }
  }

  /// The state, in one or two words.
  public static func badge(_ c: Connection) -> (text: String, tone: SecretsBadge.Tone) {
    // Google's keys are the guided setup's first step, not a key to find in Secrets.
    if c.id == "google" && c.state == .needsKeys { return (String(localized: "Not set up"), .off) }
    return switch c.state {
    case .needsKeys: (String(localized: "Needs a key"), .warn)
    case .off: (String(localized: "Off"), .off)
    case .switching: (c.module?.on == false ? String(localized: "Switching off") : String(localized: "Switching on"), .off)
    case .ready: c.kind == .toggle && c.id != "tailnet" ? (String(localized: "On"), .good)
      : c.kind == .toggle ? (String(localized: "Not signed in"), .warn) : (String(localized: "Not connected"), .off)
    case .connected: c.kind == .toggle && c.id != "tailnet" ? (String(localized: "On"), .good) : (String(localized: "Connected"), .good)
    case .failed: (String(localized: "Failed"), .bad)
    }
  }

  /// A row drawn from the catalog this app ships, until the server says where it stands.
  public static var checking: (text: String, tone: SecretsBadge.Tone) { (String(localized: "Checking…"), .off) }

  /// The badge's word in English, as the server would say it.
  public static func englishBadge(_ c: Connection) -> String {
    if c.id == "google" && c.state == .needsKeys { return "Not set up" }
    return switch c.state {
    case .needsKeys: "Needs a key"
    case .off: "Off"
    case .switching: c.module?.on == false ? "Switching off" : "Switching on"
    case .ready: c.kind == .toggle && c.id != "tailnet" ? "On" : c.kind == .toggle ? "Not signed in" : "Not connected"
    case .connected: c.kind == .toggle && c.id != "tailnet" ? "On" : "Connected"
    case .failed: "Failed"
    }
  }

  /// The button that opens a missing key: by what it is called ("Set the WhatsApp backup key…").
  public static func setTitle(_ k: Connection.NeededKey) -> String { String(localized: "Set the \(k.label)…") }

  /// Half the height of the title's capitals (13 pt body text): where its middle sits above the baseline.
  public static let capMiddle: CGFloat = 4.5

  /// The server's sentence, unless it only says what the badge says, or only names the keys the Set buttons under it
  /// name ("Needs the WhatsApp backup key" above "Set the WhatsApp backup key…").
  public static func showsDetail(_ c: Connection) -> Bool {
    // "Needs your Google OAuth client (Settings ▸ Secrets)": Set Up… does that now.
    if c.id == "google" && c.state == .needsKeys { return false }
    let d = c.detail.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".…"))
    // The server's words are English: the badge's English word counts too ("Off" under "Выключено").
    let said = [badge(c).text, englishBadge(c)].map { $0.lowercased() }
    if d.isEmpty || said.contains(d.lowercased()) { return false }
    let low = d.lowercased(), labels = c.needsKeys.map { $0.label.lowercased() }
    if !labels.isEmpty, labels.allSatisfy(low.contains), low.count <= labels.reduce(0) { $0 + $1.count } + 8 * labels.count + 8 { return false }
    return true
  }

  /// The sign-in button's words.
  public static func action(_ c: Connection, active: Bool) -> String {
    if active { return String(localized: "Continue…") }
    if c.id == "google" && (c.state == .needsKeys || c.state == .off || c.state == .ready) { return String(localized: "Set Up…") }
    if c.state == .connected { return c.id == "google" ? String(localized: "Add Account…") : String(localized: "Sign In Again…") }
    return c.state == .failed ? String(localized: "Try Again…") : String(localized: "Connect…")
  }
}

/// One row of Settings ▸ Connections, the connector catalog and the first run's step: the symbol on the middle of the
/// title's capitals, the title and its state, what can be done on the right, and the lines under it.
public struct ConnectorRowLayout<Actions: View, Below: View>: View {
  let symbol: String
  let title: String
  var badge: (text: String, tone: SecretsBadge.Tone)?
  /// The name its words are measured by in `--captures`.
  var probe: String
  /// Its action is a switch: on the iPhone the switch sits at the title line's end, centred on it, with the state under
  /// the title (an iOS settings row; beside the title the state pushed the switch down, and on the SE onto a line of
  /// its own). The Mac's row is the same as every other.
  var switchRow = false
  @ViewBuilder var actions: Actions
  @ViewBuilder var below: Below

  public init(symbol: String, title: String, badge: (text: String, tone: SecretsBadge.Tone)? = nil, probe: String, switchRow: Bool = false,
              @ViewBuilder actions: () -> Actions, @ViewBuilder below: () -> Below) {
    self.symbol = symbol; self.title = title; self.badge = badge; self.probe = probe; self.switchRow = switchRow
    self.actions = actions(); self.below = below()
  }

  public var body: some View {
    // The symbol's middle on the middle of the title's capitals (its bottom on the baseline sat it a few points high).
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: symbol).font(.title2).foregroundStyle(.secondary).frame(width: 30)
        .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + ConnectionRow.capMiddle }
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        #if os(iOS)
        if switchRow {
          HStack(alignment: .center, spacing: 8) {
            Text(title).fixedSize(horizontal: false, vertical: true).contrastProbe("\(probe) title")
            Spacer(minLength: 8)
            actions.fixedSize()
          }
          // The title is centred on the switch: the symbol's middle on the line's middle, as on a row without one.
          .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + ConnectionRow.capMiddle }
          if let badge { SecretsBadge(text: badge.text, tone: badge.tone, probe: "\(probe) badge") }
        } else {
          header
        }
        #else
        header
        #endif
        below
      }
    }
    .padding(.vertical, 3)
    #if os(iOS)
    // In an iPhone list a row of plain buttons is one tap target that fires them all (a row's "Set the … key" opened
    // its last key, never the one tapped): each button is its own target.
    .buttonStyle(.borderless)
    #endif
  }

  /// Side by side where they fit; on a narrow screen the button goes under the title and its state.
  private var header: some View {
    RowHeader {
      Text(title).contrastProbe("\(probe) title")
    } badge: {
      if let badge { SecretsBadge(text: badge.text, tone: badge.tone, probe: "\(probe) badge") }
    } action: {
      actions
    }
  }
}

/// Something under way, in a row: a small spinner and its words.
struct ConnectWorking: View {
  let text: String

  var body: some View {
    HStack(spacing: 6) {
      ProgressView().controlSize(.small)
      Text(text).font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// The keys a connection or connector still needs, each by what it is called ("Set the WhatsApp backup key…"); its
/// variable name only opens it where it is set (`openSecret`: the Mac's Settings ▸ Secrets ▸ API Keys). Side by side
/// when they fit, one under the other when not.
struct NeededKeyButtons: View {
  let keys: [Connection.NeededKey]
  /// Before the key opens (a sheet that would stand in its way closes).
  var before: () -> Void = {}
  @Environment(\.openSecret) private var openSecret

  var body: some View {
    if !keys.isEmpty {
      let buttons = ForEach(keys) { k in
        Button(ConnectionRow.setTitle(k)) { before(); openSecret?(k.key) }
          .help(String(localized: "Opens Settings ▸ Secrets ▸ API Keys"))
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { buttons }
        VStack(alignment: .leading, spacing: 6) { buttons }
      }
      .padding(.top, 2)
    }
  }
}

/// The server could not be reached, or polling gave up: one plain line, with Try Again once polling stopped. What is on
/// screen stays (the last list known) and nothing is in the way: Skip and Done keep working.
struct ConnectOfflineNote: View {
  let model: ConnectionsModel
  let text: String

  var body: some View {
    if model.offline || (model.stalled && model.loadProblem != nil && !model.unavailable) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Label(text, systemImage: "wifi.slash").font(.callout).foregroundStyle(SecretsBadge.warnText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("offline note")
        Spacer(minLength: 8)
        if model.stalled { Button("Try Again") { model.retry() } }
      }
    }
  }
}

// MARK: - WhatsApp phones

// feature: connect.whatsapp
/// Connections ▸ WhatsApp's phones (`phones`), one row each, named by the last four digits of its number: the Google
/// account its backup goes to and the WhatsApp Business switch; another phone also its sign-in to that account (the
/// WhatsApp sign-in's own sheet, for this phone) and its backup key, opened where it is set (Settings ▸ Secrets).
struct WhatsAppPhonesSection: View {
  let model: ConnectionsModel
  let phones: [WhatsAppPhone]
  @State private var signingIn: WhatsAppPhone?

  var body: some View {
    Section {
      ForEach(Array(phones.enumerated()), id: \.element.id) { i, p in
        WhatsAppPhoneRow(phone: p, model: model) { signingIn = p }
          .id(i == 0 ? ConnectionsSettings.phonesAnchor : p.number)
      }
      .sheet(item: $signingIn) { p in
        HistoryImportSheet(model: model, only: .whatsapp, phone: p.number, polls: false) { signingIn = nil; Task { await model.load() } }
      }
    } header: {
      Text("WhatsApp Phones")
    } footer: {
      Text("Each phone backs up to its own Google account or to the main phone's. Changes count from the next import.")
        .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("phones footer")
    }
  }
}

/// One WhatsApp phone: its last four digits, signed in or not, Sign In…, its Google account (Edit…), the Business
/// switch and its backup key. The main phone: its account and the switch only (its sign-in and key are the WhatsApp
/// row's).
struct WhatsAppPhoneRow: View {
  let phone: WhatsAppPhone
  let model: ConnectionsModel
  let signIn: () -> Void
  @State private var editing = false
  @State private var email = ""
  @Environment(\.openSecret) private var openSecret

  private var p: WhatsAppPhone { phone }
  private var call: String { ConnectionsModel.phoneKey(p.number) }
  private var busy: Bool { model.working.contains(call) }
  private var signInRunning: Bool { model.login("whatsapp").map { !$0.finished } ?? false }

  var body: some View {
    ConnectorRowLayout(symbol: "iphone", title: Self.title(p), badge: p.first ? nil : Self.badge(p), probe: "phone \(p.last4)") {
      if !p.first {
        Button(p.signedIn ? String(localized: "Sign In Again…") : String(localized: "Sign In…")) { signIn() }
          .disabled(!model.known || model.offline || signInRunning || busy)
      }
    } below: {
      account
      HStack(alignment: .center, spacing: 8) {
        Text("WhatsApp Business").font(.callout).contrastProbe("phone \(p.last4) business")
        Spacer(minLength: 8)
        if busy { ProgressView().controlSize(.small) }
        Toggle("WhatsApp Business", isOn: Binding(get: { p.business }, set: { on in Task { await model.setPhone(p.number, business: on) } }))
          .labelsHidden().toggleStyle(.switch).disabled(!model.known || model.offline || busy)
      }
      if !p.first { backupKey }
      if let e = model.errors[call] {
        Text(e).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
  }

  /// The Google account its backup goes to; another phone's can be changed, or set back to the main phone's.
  @ViewBuilder private var account: some View {
    if editing {
      TextField("Google account of the backup", text: $email).textFieldStyle(.roundedBorder).autocorrectionDisabled()
        .textContentType(.emailAddress)
        .onSubmit { save(email) }
      HStack(spacing: 8) {
        Button("Save") { save(email) }.disabled(!ConnectFormat.validEmail(email) || busy)
        Button("Same as Main Phone") { save("") }.disabled(busy || !p.ownEmail)
        Spacer(minLength: 0)
        Button("Cancel") { editing = false }
      }
      .fixedSize(horizontal: false, vertical: true)
    } else {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(Self.accountWords(p)).font(.callout).foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("phone \(p.last4) account")
        Spacer(minLength: 8)
        if !p.first {
          Button("Edit…") { email = p.ownEmail ? p.email : ""; editing = true }.disabled(!model.known || model.offline || busy)
        }
      }
    }
  }

  /// Its backup key: set (its own, or the main phone's), or not; its page in Settings ▸ Secrets.
  private var backupKey: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text("Backup key").font(.callout).foregroundStyle(SecretsBadge.quietText).contrastProbe("phone \(p.last4) key label")
      SecretsBadge(text: Self.keyWords(p), tone: Self.keyTone(p), probe: "phone \(p.last4) key")
      Spacer(minLength: 8)
      if !p.key.isEmpty {
        Button(p.ownKey ? String(localized: "Change…") : String(localized: "Set…")) { openSecret?(p.key) }
          .help(String(localized: "Opens Settings ▸ Secrets ▸ API Keys"))
      }
    }
  }

  private func save(_ value: String) {
    guard value.isEmpty || ConnectFormat.validEmail(value) else { return }
    editing = false
    Task { await model.setPhone(p.number, email: value) }
  }

  /// "Phone ending in 0456"; the main phone says so.
  static func title(_ p: WhatsAppPhone) -> String {
    p.first ? String(localized: "Main phone ending in \(p.last4)") : String(localized: "Phone ending in \(p.last4)")
  }

  static func badge(_ p: WhatsAppPhone) -> (text: String, tone: SecretsBadge.Tone) {
    p.signedIn ? (String(localized: "Signed in"), .good) : (String(localized: "Not signed in"), .warn)
  }

  /// Where its backup goes: its own account, or the main phone's.
  static func accountWords(_ p: WhatsAppPhone) -> String {
    if !p.first && !p.ownEmail { return String(localized: "Google account: same as main phone") }
    return p.email.isEmpty ? String(localized: "Google account: not set yet") : String(localized: "Google account: \(p.email)")
  }

  /// Its own key, or none of its own: then the main phone's is tried (as Android says it).
  static func keyWords(_ p: WhatsAppPhone) -> String {
    p.ownKey ? String(localized: "Its own") : String(localized: "Not set · the main phone's key is tried")
  }

  /// Its own: good; none of its own, the main phone's set: quiet; no key at all: a warning.
  static func keyTone(_ p: WhatsAppPhone) -> SecretsBadge.Tone { p.ownKey ? .good : p.keySet ? .off : .warn }
}
