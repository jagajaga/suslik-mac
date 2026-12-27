// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import SuslikKit

// feature: connect.extensions
/// Every service is an extension (spec §7, D20; docs/API.md "Extensions"), drawn by one row (ExtensionRow, on the shared
/// ConnectorRowLayout) and one sheet (ExtensionSheet, on SecretsSheet), chosen by the schema's kinds only: the sign-in
/// kind (`SignIn.Kind`) picks each way's block, the model's parts pick the sections (ExtensionLayout). No screen here
/// knows a service by its id; the six connections keep their own rows and sheets until their migrations.
///
/// The sheet's sections, in order, each only when the model has it: what it is and where it stands; one sign-in block
/// per way (the browser, the guided setup of his own client with the loopback redirect, a device link's QR code and
/// then what it asks, the service's page in a web view that keeps nothing, a token, a form, keys in Secrets), a 501
/// not_enabled from the server being that block's "not available yet" while the sheet stays; the accounts; "What Suslik
/// keeps"; runs with "Copy Now"; "Add to memory"; backup (read-only in step 1, never claiming more than is true);
/// settings; Turn On, Turn Off and Disconnect. A device link's link is shown as text only: this app opens no such link.
/// Values typed here are taken from the form before they are sent, and the form is emptied when the sheet goes away.

/// One extension's row: its symbol (the description's), title and state, what it adds, the server's line, the keys it
/// still needs, and the button that opens its sheet.
struct ExtensionRow: View {
  let ext: Extension
  let model: ConnectionsModel
  let open: () -> Void
  /// Your Connectors' row: it also says what its memory holds while it is connected or still feeding memory.
  var withMemory = false
  /// A sheet the row is in, closed before Settings opens on a key.
  var before: () -> Void = {}

  var body: some View {
    let e = ext
    let unconfirmed = Self.unconfirmed(e, model)
    ConnectorRowLayout(symbol: Self.symbol(e), title: e.title, badge: Self.shownBadge(e, model), probe: e.id) {
      Button(Self.action(e)) { open() }.disabled(!model.known || model.offline)
    } below: {
      if !e.blurb.isEmpty {
        Text(PlainText.flow(e.blurb)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("\(e.id) blurb")
      }
      if !unconfirmed, let line = Self.detail(e, known: model.known) {
        Text(line).font(.callout).foregroundStyle(e.state == .failed ? SecretsBadge.badText : Color.primary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("\(e.id) detail")
      }
      if model.known, withMemory, let m = Self.memory(e) {
        Text(ConnectorMemorySwitch.words(m, state: ConnectorMemorySwitch.state(e.memory?.source)))
          .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("\(e.id) memory")
      }
      if model.known, e.kind == .keys { NeededKeyButtons(keys: e.needs, before: before) }
    }
  }

  /// Its memory as Your Connectors' row says it (the old row's words): while it is connected, or off but still
  /// feeding memory; nil without a memory part.
  static func memory(_ e: Extension) -> MoreConnector.Memory? {
    guard let m = e.memory, m.on || e.state == .connected else { return nil }
    return MoreConnector.Memory(on: m.on, episodes: m.episodes, ready: m.ready)
  }

  /// The description's SF Symbol; a puzzle piece when it has none.
  static func symbol(_ e: Extension?) -> String { e?.icon.map(\.sf).flatMap { $0.isEmpty ? nil : $0 } ?? "puzzlepiece.extension" }

  /// A read-only row whose state no answer in this visit of the page has confirmed: nothing of the old state is shown.
  static func unconfirmed(_ e: Extension, _ model: ConnectionsModel) -> Bool { ExtensionLayout.readOnly(e) && !model.confirmed }

  /// The badge as drawn: "Checking…" before the server's states are known, "Not confirmed yet" for a read-only row
  /// this visit has not confirmed, else its state's.
  static func shownBadge(_ e: Extension, _ model: ConnectionsModel) -> (text: String, tone: SecretsBadge.Tone) {
    if !model.known { return ConnectionRow.checking }
    if unconfirmed(e, model) { return (ExtensionLayout.unconfirmed(offline: false), .off) }
    return badge(e)
  }

  /// Its state, in one or two words. A read-only row's is its state's word alone (neutral when it needs a sign-in: that
  /// is not a failure); one signed in but turned off is Off.
  static func badge(_ e: Extension) -> (text: String, tone: SecretsBadge.Tone) {
    if ExtensionLayout.readOnly(e) {
      let tone: SecretsBadge.Tone = switch e.state.drawn {
      case .connecting: .busy
      case .connected, .running: .good
      case .failed: .bad
      case .needsKeys, .late: .warn
      case .off, .needsSignin, .unavailable, .unknown: .off
      }
      return (ExtensionLayout.readOnlyWord(e), tone)
    }
    if e.login != nil { return (String(localized: "Waiting for you"), .warn) }
    if ExtensionLayout.turnedOff(e) { return (String(localized: "Off"), .off) }
    return switch e.state.drawn {
    case .off: e.needs.isEmpty ? (e.kind == .needsNothing ? String(localized: "Off") : String(localized: "Not connected"), .off)
      : (String(localized: "Needs a key"), .warn)
    case .needsKeys: (String(localized: "Needs a key"), .warn)
    case .needsSignin: (String(localized: "Sign in again"), .warn)
    case .connecting: (String(localized: "Connecting"), .busy)
    case .connected: (e.kind == .needsNothing ? String(localized: "On") : String(localized: "Connected"), .good)
    case .running: (String(localized: "Running"), .busy)
    case .late: (String(localized: "Late"), .warn)
    case .failed: (String(localized: "Failed"), .bad)
    case .unavailable, .unknown: (String(localized: "Unavailable"), .off)
    }
  }

  /// The server's line, unless it only says what the badge says, or only names the keys the Set buttons name. A
  /// read-only row's is the server's whole text (its word is the badge).
  static func detail(_ e: Extension, known: Bool) -> String? {
    if ExtensionLayout.readOnly(e) { return known && !e.detail.isEmpty ? e.detail : nil }
    let line = ExtensionLayout.line(e, known: known)
    let d = line.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".…")).lowercased()
    if d.isEmpty || d == badge(e).text.lowercased() { return nil }
    if e.kind == .keys, line == ExtensionLayout.needsLine(e) { return nil }
    return line
  }

  /// The button's words: Continue while a sign-in waits, Connect while one is offered and nothing is signed in, else
  /// Details.
  static func action(_ e: Extension) -> String {
    if e.login != nil { return String(localized: "Continue…") }
    if e.offers(Extension.Action.signin) && e.accounts.isEmpty && e.state != .connected { return String(localized: "Connect…") }
    return String(localized: "Details…")
  }
}

/// One extension's sheet: the sections ExtensionLayout gives, in their order, each drawn by its kind.
public struct ExtensionSheet: View {
  let id: String
  let connections: ConnectionsModel
  var width: CGFloat
  /// What the sheet is in (the catalog) closes too before a key opens in Settings.
  var leave: (() -> Void)?
  let close: () -> Void
  @State private var model: ExtensionSheetModel
  /// The sections' own height (the Mac's sheet scrolls past `maxHeight`).
  @State private var height: CGFloat = 0
  /// What he typed into a sign-in's fields and what a sign-in asks for; emptied once sent and when the sheet goes.
  @State private var entry = ConnectorEntry()
  /// The settings he changed and has not saved.
  @State private var edits: [String: String] = [:]
  @State private var disconnecting: Extension.Account?
  @State private var turningOff = false

  /// The width of the sheet on the Mac (the iPhone's is the screen's).
  public static let width: CGFloat = 480
  /// The most the Mac's sections take before they scroll: the sheet with its title and Done fits the smallest Settings
  /// window (560 high).
  public static let maxHeight: CGFloat = 420
  /// How much of the Mac's scroll area stays the sheet's own beside the service's page (embedded-web), which takes the
  /// wheel over itself: wherever the sections are scrolled, the wheel there still scrolls the sheet.
  public static let sheetsOwn: CGFloat = 100
  /// The service's page: on the Mac it leaves `sheetsOwn` of the scroll area to the sheet; the iPhone's sheet scrolls
  /// around it by its own edges.
  #if os(macOS)
  static let pageHeight: CGFloat = maxHeight - sheetsOwn
  #else
  static let pageHeight: CGFloat = 420
  #endif

  public init(id: String, model: ConnectionsModel, width: CGFloat = ExtensionSheet.width, leave: (() -> Void)? = nil, close: @escaping () -> Void) {
    self.id = id; self.connections = model; self.width = width; self.leave = leave; self.close = close
    _model = State(initialValue: ExtensionSheetModel(id: id, connections: model, demo: model.backend is DemoBackend))
  }

  /// For pictures and tests: a sheet whose calls already went (a sign-in waiting, a kind not built).
  public init(sheet: ExtensionSheetModel, width: CGFloat = ExtensionSheet.width, close: @escaping () -> Void) {
    self.id = sheet.id; self.connections = sheet.connections; self.width = width; self.close = close
    _model = State(initialValue: sheet)
  }

  public var body: some View {
    let e = model.current
    SecretsSheet(title: e?.title ?? id, width: width, close: finish) {
      if let e {
        ConnectOfflineNote(model: connections, text: ConnectSources.offline)
        #if os(macOS)
        // The sections scroll once they are taller than the room there is (the iPhone's sheet scrolls already).
        ScrollView {
          sections(e).padding(.trailing, 14)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(height, 1), Self.maxHeight))
        #else
        sections(e)
        #endif
      } else {
        Text("This service is not on your server any more.").foregroundStyle(SecretsBadge.quietText).contrastProbe("ext gone")
      }
    }
    // While a sign-in or a switch moves, it is read again (the page under the sheet may not be polling).
    .task(id: model.moving) {
      while model.moving && !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard !Task.isCancelled else { return }
        await model.refresh()
      }
    }
    .confirmationDialog(Text("Disconnect \(disconnecting?.name ?? "")?"),
                        isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } })) {
      Button("Disconnect", role: .destructive) {
        let a = disconnecting
        Task { if let a { await model.removeAccount(a.label) } }
      }
    } message: {
      Text("Suslik stops reading it. What it already remembers stays. You can connect it again anytime.")
    }
    .confirmationDialog(Text("Turn \(e?.title ?? id) off?"), isPresented: $turningOff) {
      Button("Turn Off", role: .destructive) { Task { await model.setOn(false) } }
    } message: {
      Text("It stops; what it already put into memory stays.")
    }
    // What he typed does not outlive the sheet; no listener stays behind.
    .onDisappear { entry.clear(); edits = [:]; model.close() }
  }

  private var busy: Bool { model.sending != nil || connections.offline || !connections.known }

  private func sections(_ e: Extension) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(shownSections(e), id: \.self) { s in
        if s != .header { Divider() }
        section(s, e)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// A read-only row this visit has not confirmed: its header only; else what ExtensionLayout gives (memory once the
  /// states are the server's).
  private func shownSections(_ e: Extension) -> [ExtensionLayout.Section] {
    ExtensionRow.unconfirmed(e, connections) ? [.header] : ExtensionLayout.sections(e, notBuilt: model.notBuilt, known: connections.known)
  }

  @ViewBuilder private func section(_ s: ExtensionLayout.Section, _ e: Extension) -> some View {
    switch s {
    case .header: header(e)
    case .signin: signIn(e)
    case .accounts: accounts(e)
    case .stores: stores(e)
    case .runs: runs(e)
    case .memory: memory(e)
    case .backup: backup(e)
    case .settings: settings(e)
    case .end: end(e)
    }
  }

  // MARK: 1. What it is, where it stands

  @ViewBuilder private func header(_ e: Extension) -> some View {
    if !e.blurb.isEmpty { Text(PlainText.flow(e.blurb)).fixedSize(horizontal: false, vertical: true).contrastProbe("ext blurb") }
    if !e.reads.isEmpty {
      Text(e.reads).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("ext reads")
    }
    // A page that helps set it up (https only: Extension.Link).
    if let link = e.link {
      HStack {
        Button { Platform.open(link.url) } label: { Label(link.title.isEmpty ? String(localized: "Open the Page") : link.title, systemImage: "arrow.up.forward.app") }
          .help(link.url.absoluteString)
        Spacer()
      }
    }
    let b = ExtensionRow.shownBadge(e, connections)
    let unconfirmed = ExtensionRow.unconfirmed(e, connections)
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      SecretsBadge(text: b.text, tone: b.tone, probe: "ext badge")
      // A sign-in under way says its words in its block.
      if e.login == nil, !unconfirmed, let line = Self.headerLine(e, known: connections.known) {
        Text(line).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("ext detail")
      }
      Spacer(minLength: 0)
    }
    // What is being sent, while the server answers it.
    if let s = model.sending, let line = Self.sendingLine(s, e) { ConnectWorking(text: line) }
    // Its old connector's last run, when it lists no runs of its own.
    if !unconfirmed, let r = ExtensionLayout.lastRun(connections.list?.more, e) {
      Text(MoreConnectorSheet.lastRun(r)).font(.callout).foregroundStyle(r.end.words)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("ext last run")
    }
    if let f = model.failure {
      Text(f).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .contrastProbe("ext failure")
    }
  }

  /// The server's line beside the badge, saying each thing once: "Connected: Ann" next to "Connected" is "Ann", and a
  /// line that only names who is signed in is left to "Signed in as" below.
  static func headerLine(_ e: Extension, known: Bool) -> String? {
    if ExtensionLayout.readOnly(e) { return ExtensionRow.detail(e, known: known) }
    guard var line = ExtensionRow.detail(e, known: known) else { return nil }
    let badge = ExtensionRow.badge(e).text
    if line.lowercased().hasPrefix(badge.lowercased() + ":") {
      line = String(line.dropFirst(badge.count + 1)).trimmingCharacters(in: .whitespaces)
    }
    let names = e.accounts.map { $0.name.isEmpty ? $0.label : $0.name }
    if line.isEmpty || (!names.isEmpty && line == names.joined(separator: ", ")) { return nil }
    return line
  }

  /// What the sheet waits for while [sending] (ExtensionSheetModel's key) is on its way: a sign-in and what it asks for
  /// are checked with the service, a switch or a setting confirmed by the server; nil for what shows its own progress.
  static func sendingLine(_ sending: String, _ e: Extension) -> String? {
    if ["on", "settings"].contains(sending) { return String(localized: "Waiting for your server to confirm the change…") }
    if ["memory", "account"].contains(sending) { return nil }
    return String(localized: "Connecting… Your server checks with \(e.title); this can take up to two minutes.")
  }

  // MARK: 2. Signing in: one block per way, by its kind

  @ViewBuilder private func signIn(_ e: Extension) -> some View {
    let blocks = ExtensionLayout.blocks(e, notBuilt: model.notBuilt)
    ForEach(Array(blocks.enumerated()), id: \.element.id) { i, b in
      VStack(alignment: .leading, spacing: 8) {
        ConnectGroupHeader(title: ExtensionLayout.blockTitle(b.way, first: i == 0, signedIn: ExtensionLayout.addsAccount(e)))
        switch b.state {
        case .notBuilt:
          Label(String(localized: "Not available on your server yet: it comes with a newer version of it."), systemImage: "clock")
            .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("ext not built")
        case .unknownKind:
          Label(String(localized: "This way of signing in needs a newer version of Suslik."), systemImage: "info.circle")
            .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("ext unknown kind")
        case .ready, .waiting:
          block(e, b.way, waiting: b.state == .waiting)
        }
      }
    }
  }

  @ViewBuilder private func block(_ e: Extension, _ way: SignIn.Way, waiting: Bool) -> some View {
    switch way.kind {
    case .oauth2: if way.ownerClient { guided(e, way, waiting: waiting) } else { browser(e, way, waiting: waiting) }
    case .deviceLink: deviceLink(e, way, waiting: waiting)
    case .embeddedWeb: web(e, way, waiting: waiting)
    case .token, .form: fields(e, way, waiting: waiting)
    case .keys: keys(e)
    case .needsNothing, .unknown: EmptyView()
    }
  }

  /// oauth2: the service's sign-in page in the browser; the server's callback finishes it.
  @ViewBuilder private func browser(_ e: Extension, _ way: SignIn.Way, waiting: Bool) -> some View {
    if waiting {
      ConnectWorking(text: e.login?.detail.isEmpty == false ? e.login!.detail : String(localized: "Sign in on the page that opened, then come back here."))
      waitingButtons(e, reopen: e.login?.url)
    } else {
      if !way.steps.isEmpty { ConnectSteps(steps: way.steps, probe: "ext step") }
      Button {
        Task {
          if way.catches {
            await model.catchSignIn(way, window: SignInBrowser.window()) { Platform.open($0) }
          } else {
            await model.signIn(way) { Platform.open($0) }
          }
        }
      } label: {
        Label(way.label.isEmpty ? String(localized: "Sign In") : way.label, systemImage: "arrow.up.forward.app")
      }
      .disabled(busy)
    }
  }

  /// oauth2 with his own client: the guided block. Its steps, its setup checks in order, then the sign-in, whose
  /// answer comes back to this device itself (LoopbackListener).
  @ViewBuilder private func guided(_ e: Extension, _ way: SignIn.Way, waiting: Bool) -> some View {
    if waiting {
      ConnectWorking(text: e.login?.detail.isEmpty == false ? e.login!.detail
                     : String(localized: "Sign in and allow access on the page that opened, then come back here."))
      waitingButtons(e, reopen: e.login?.url)
    } else {
      if !way.steps.isEmpty { ConnectSteps(steps: way.steps, probe: "ext guided step") }
      ForEach(way.checks) { check in
        let c = check.name
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(check.shown).font(.callout).fixedSize(horizontal: false, vertical: true).contrastProbe("ext check \(c)")
            if model.checking == c {
              ProgressView().controlSize(.small)
            } else if let ok = model.checked[c] {
              SecretsBadge(text: ok ? String(localized: "Passed") : String(localized: "Not yet"), tone: ok ? .good : .bad, probe: "ext check \(c) badge")
            }
            Spacer(minLength: 8)
            Button(model.checked[c] == nil ? String(localized: "Check") : String(localized: "Check Again")) { Task { await model.setupCheck(c) } }
              .controlSize(.small).disabled(busy || model.checking != nil)
          }
          if model.checked[c] == false, let why = model.checkWhy[c], !why.isEmpty {
            Text(why).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          }
        }
      }
      Button {
        // The iPhone's page opens over the app, which must stay in front to hear the answer (feature: connect.extensions).
        Task { await model.guidedSignIn(way, window: SignInBrowser.window()) { Platform.open($0) } }
      } label: {
        Label(way.label.isEmpty ? String(localized: "Sign In") : way.label, systemImage: "arrow.up.forward.app")
      }
      .disabled(busy)
    }
  }

  /// device-link: Link starts it; then the QR code (and its link, as text: to open on the device the service runs on,
  /// never by this app), then what the service asks (a two-step password), sent once.
  @ViewBuilder private func deviceLink(_ e: Extension, _ way: SignIn.Way, waiting: Bool) -> some View {
    if let l = e.login, waiting {
      switch l.state {
      case .qr:
        if let qr = l.qr {
          HStack { Spacer(); PairQR(matrix: qr.modules, points: 220, frameName: "ext-qr", label: String(localized: "QR code to link it as a device")); Spacer() }
        }
        Text(l.detail.isEmpty ? String(localized: "Scan the code with the app on the device where the service runs.") : l.detail)
          .font(.callout).fixedSize(horizontal: false, vertical: true).contrastProbe("ext qr detail")
        if let link = l.link {
          VStack(alignment: .leading, spacing: 2) {
            Text("Or open this link on that device:").font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("ext link label")
            Text(verbatim: link).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              .contrastProbe("ext link")
          }
        }
        waitingButtons(e, reopen: nil)
      case .input:
        Text(l.detail.isEmpty ? String(localized: "One more thing to finish linking.") : l.detail).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("ext input detail")
        if let asked = l.input {
          let f = MoreConnector.Field(name: asked.name, label: asked.label, secret: asked.secret)
          ConnectorFieldRow(field: f, entry: entry)
          HStack {
            Button("Send") { send([f]) }.disabled(busy || entry[f.name].trimmingCharacters(in: .whitespaces).isEmpty)
            Spacer()
          }
          if asked.secret { secretNote }
        }
        waitingButtons(e, reopen: nil)
      case .openURL, .done, .unknown:
        ConnectWorking(text: l.detail.isEmpty ? String(localized: "Linking…") : l.detail)
        waitingButtons(e, reopen: nil)
      }
    } else {
      if !way.steps.isEmpty { ConnectSteps(steps: way.steps, probe: "ext step") }
      Button {
        Task { await model.signIn(way) { _ in } }
      } label: {
        Label(way.label.isEmpty ? String(localized: "Link") : way.label, systemImage: "qrcode")
      }
      .disabled(busy)
    }
  }

  /// embedded-web: the service's own sign-in page in a web view that keeps nothing (GoogleSignInView), waiting for the
  /// cookie its sign-in names; the cookie goes to the server once. The demo has no page: it sends its stand-in.
  @ViewBuilder private func web(_ e: Extension, _ way: SignIn.Way, waiting: Bool) -> some View {
    if waiting {
      // The way's page and cookie; an older server says them in the sign-in itself.
      if let url = way.url ?? e.login?.url, let cookie = way.cookie ?? e.login?.input?.name, !model.demo {
        GoogleSignInView(url: url, cookie: cookie) { value in Task { await model.sendInput([cookie: value]) } }
          .frame(height: Self.pageHeight)
          .border(Color.separatorLine)
      }
      ConnectWorking(text: e.login?.detail.isEmpty == false ? e.login!.detail : String(localized: "Sign in on the service's page."))
      waitingButtons(e, reopen: nil)
    } else {
      if way.steps.isEmpty {
        Text("The page opens here and forgets everything once it closes.").font(.callout).foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("ext web note")
      } else {
        ConnectSteps(steps: way.steps, probe: "ext step")
      }
      Button {
        Task { await model.signIn(way) { _ in } }
      } label: {
        Label(way.label.isEmpty ? String(localized: "Sign In") : way.label, systemImage: "globe")
      }
      .disabled(busy)
    }
  }

  /// token and form: their field rows (a secret one is a secure field), checked as he types, and Connect; when the
  /// service then asks for more (an emailed code), those fields and Send.
  @ViewBuilder private func fields(_ e: Extension, _ way: SignIn.Way, waiting: Bool) -> some View {
    if waiting {
      let asked = e.login?.fields ?? []
      Text(e.login?.detail.isEmpty == false ? e.login!.detail : String(localized: "One more thing to finish signing in."))
        .fixedSize(horizontal: false, vertical: true).contrastProbe("ext waiting")
      if !asked.isEmpty {
        ForEach(asked) { f in ConnectorFieldRow(field: f, entry: entry) }
        HStack {
          Button("Send") { send(asked) }.disabled(busy || !entry.ready(asked))
          Spacer()
        }
      }
      waitingButtons(e, reopen: nil)
    } else {
      if !way.steps.isEmpty { ConnectSteps(steps: way.steps, probe: "ext step") }
      ForEach(way.fields) { f in ConnectorFieldRow(field: f, entry: entry, labelled: way.kind != .token || way.fields.count > 1) }
      if way.fields.contains(where: \.secret) { secretNote }
      HStack {
        Button(way.kind == .token || way.label.isEmpty ? String(localized: "Connect") : way.label) { connect(way) }
          .disabled(busy || !entry.ready(way.fields))
        Spacer()
      }
    }
  }

  /// keys: "Set the …" buttons by what each key is called, opening it where it is set (Settings ▸ Secrets).
  @ViewBuilder private func keys(_ e: Extension) -> some View {
    NeededKeyButtons(keys: e.needs, before: { finish(); leave?() })
    Text(Self.keysNote).font(.caption).foregroundStyle(SecretsBadge.quietText)
      .fixedSize(horizontal: false, vertical: true).contrastProbe("ext keys note")
  }

  /// Where a key is set: the Mac's Settings ▸ Secrets; the iPhone has no Secrets page, each key opens a page of its own.
  static var keysNote: String {
    #if os(macOS)
    String(localized: "Keys live in Settings ▸ Secrets. After you set one, come back here to check the status.")
    #else
    String(localized: "Each key opens on a page of its own. After you set one, come back here to check the status.")
    #endif
  }

  /// A sign-in under way: the page again (the browser kinds), and Cancel.
  @ViewBuilder private func waitingButtons(_ e: Extension, reopen: URL?) -> some View {
    HStack(spacing: 8) {
      if let reopen, !model.demo { Button("Open the Page Again") { model.reopenPage(reopen) { Platform.open($0) } } }
      Button("Cancel Sign-In", role: .destructive) { Task { await model.cancel() } }.disabled(connections.offline)
      Spacer()
    }
  }

  private var secretNote: some View {
    Text("Sent to your server once; never kept on this device or shown again.").font(.caption).foregroundStyle(SecretsBadge.quietText)
      .fixedSize(horizontal: false, vertical: true).contrastProbe("ext secret note")
  }

  // MARK: 3. Accounts

  @ViewBuilder private func accounts(_ e: Extension) -> some View {
    ConnectGroupHeader(title: String(localized: "Signed in as"))
    ForEach(e.accounts) { a in
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Label {
          Text(a.name.isEmpty ? a.label : a.name).textSelection(.enabled).contrastProbe("ext account")
        } icon: {
          Image(systemName: "person.crop.circle").foregroundStyle(.secondary)
        }
        .font(.callout)
        // Its nickname, when it has a name and a nickname of its own (not the service's id).
        if let nick = Self.nickname(a, e) {
          Text(nick).font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("ext account label")
        }
      }
    }
  }

  /// "nickname home" under a signed-in name; nil without a name, a label, when the label is only the service's id, or
  /// when the name says it already.
  static func nickname(_ a: Extension.Account, _ e: Extension) -> String? {
    guard !a.name.isEmpty, !a.label.isEmpty, a.label != e.id, !a.name.localizedCaseInsensitiveContains(a.label) else { return nil }
    return String(localized: "nickname \(a.label)")
  }

  // MARK: 4. What Suslik keeps

  @ViewBuilder private func stores(_ e: Extension) -> some View {
    ConnectGroupHeader(title: String(localized: "What Suslik keeps"))
    ForEach(Array(e.stores.enumerated()), id: \.offset) { _, s in
      Label {
        VStack(alignment: .leading, spacing: 1) {
          Text(s.what).font(.callout).fixedSize(horizontal: false, vertical: true).contrastProbe("ext store")
          Text(s.sealed ? String(localized: "Encrypted") : String(localized: "Not encrypted")).font(.caption).foregroundStyle(SecretsBadge.quietText)
            .contrastProbe("ext store sealed")
        }
      } icon: {
        Image(systemName: s.sealed ? "lock" : "internaldrive").foregroundStyle(.secondary)
      }
    }
  }

  // MARK: 5. Runs

  @ViewBuilder private func runs(_ e: Extension) -> some View {
    ConnectGroupHeader(title: String(localized: "Runs"))
    ForEach(ExtensionLayout.runs(e)) { r in
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(ExtensionLayout.runTitle(r)).font(.callout).contrastProbe("ext run")
        VStack(alignment: .leading, spacing: 2) {
          Text(Self.runLine(r)).font(.callout).foregroundStyle(r.last?.end.words ?? SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe("ext run line")
          if let why = Self.runWhy(r) {
            Text(verbatim: why).font(.callout).foregroundStyle(r.last?.end.words ?? SecretsBadge.quietText)
              .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("ext run why")
          }
        }
        Spacer(minLength: 8)
        if e.runsNow.contains(r) {
          Button(ExtensionLayout.nowLabel(r)) { Task { await model.run(r) } }.controlSize(.small).disabled(busy)
        }
      }
    }
    if let ask = model.runAsked {
      // Running since he asked, until it has run: then done or failed with what the server said (ActionStatus).
      ActionStatusLine(Self.runStatus(ask, model.ran(ask)), probe: "ext run started")
    }
  }

  /// A run he started: running since then until its last run is this one; after ten minutes with no run, not known.
  static func runStatus(_ ask: ExtensionSheetModel.RunAsk, _ last: Extension.AtOk?, now: Date = Date()) -> ActionStatus {
    guard let last else {
      return now.timeIntervalSince1970 - ask.at > 600 ? .failed(at: nil, reason: String(localized: "It did not report back within ten minutes."))
        : .running(since: Date(timeIntervalSince1970: ask.at))
    }
    return ActionStatus(last.end, at: Date(timeIntervalSince1970: last.at), message: last.message)
  }

  /// "Last 2 hours ago, added 12 messages · next in 3 hours", "Last 2 hours ago, skipped", "Not run yet" (why a run did
  /// only part of its work, was skipped or failed is runWhy's).
  static func runLine(_ r: Extension.Run) -> String {
    func when(_ t: TimeInterval) -> String { When.relative(t) }
    var parts = [r.last.map { $0.end.lastLine(when($0.at)) }
                 ?? (r.next.map { $0 > 0 } == true ? String(localized: "Not run yet") : String(localized: "Not run yet; no run scheduled"))]
    if let n = r.next, n > 0 { parts.append(String(localized: "next \(when(n))")) }
    return parts.joined(separator: " · ")
  }

  /// Why its last run did only part of its work, was skipped or failed, in the server's words; nil when it was done or
  /// the server did not say.
  static func runWhy(_ r: Extension.Run) -> String? {
    guard let l = r.last, l.end.state != .done else { return nil }
    return l.end.reason
  }

  // MARK: 6. Memory

  @ViewBuilder private func memory(_ e: Extension) -> some View {
    if let m = e.memory {
      // Where it goes while the switch is sent.
      let shown = MoreConnector.Memory(on: model.memoryGoing ?? m.on, episodes: m.episodes, ready: m.ready)
      ConnectorMemorySwitch(memory: shown, state: ConnectorMemorySwitch.state(m.source), working: model.memoryGoing != nil, probe: "ext memory") { on in
        Task { await model.setMemory(on) }
      }
      .disabled(busy)
    }
  }

  // MARK: 7. Backup (read-only in step 1)

  @ViewBuilder private func backup(_ e: Extension) -> some View {
    if let b = e.backup {
      let x = connections.list?.extensions
      let v = ExtensionLayout.backup(b, summary: x?.backup, destinations: x?.destinations ?? [])
      ConnectGroupHeader(title: String(localized: "Backup"))
      Label {
        Text(v.state).contrastProbe("ext backup")
      } icon: {
        Image(systemName: b.on ? "externaldrive.badge.checkmark" : "externaldrive").foregroundStyle(.secondary)
      }
      .font(.callout)
      if let s = v.schedule { LabeledContent(String(localized: "Schedule"), value: s).font(.callout) }
      if let l = v.last {
        LabeledContent(String(localized: "Last backup"), value: When.relative(l.at)
                       + (l.ok ? "" : String(localized: ", failed"))).font(.callout)
      }
      if !v.places.isEmpty { LabeledContent(String(localized: "Goes to"), value: v.places.joined(separator: ", ")).font(.callout) }
    }
  }

  // MARK: 8. Settings

  @ViewBuilder private func settings(_ e: Extension) -> some View {
    ConnectGroupHeader(title: String(localized: "Settings"))
    ForEach(e.settings) { s in
      switch s.type {
      case .switch:
        // As every switch in the sheet ("Add to memory"): its words leading, the switch at the trailing edge.
        HStack(alignment: .center, spacing: 10) {
          Text(s.label).font(.callout).fixedSize(horizontal: false, vertical: true).contrastProbe("ext setting \(s.label)")
          Spacer(minLength: 8)
          Toggle(s.label, isOn: Binding(get: { s.value == "true" }, set: { on in Task { await model.saveSettings([s.key: on ? "true" : "false"]) } }))
            .labelsHidden().toggleStyle(.switch).disabled(busy)
        }
      case .choice, .accounts, .unknown:
        LabeledContent(s.label, value: s.value).font(.callout).textSelection(.enabled)
      case .text, .digits, .number, .email:
        VStack(alignment: .leading, spacing: 4) {
          Text(s.label).font(.callout).contrastProbe("ext setting \(s.label)")
          TextField(s.label, text: Binding(get: { edits[s.key] ?? s.value }, set: { edits[s.key] = $0 }))
            .textFieldStyle(.roundedBorder).autocorrectionDisabled()
        }
      }
    }
    let changed = edits.filter { k, v in e.settings.first { $0.key == k }?.value != v.trimmingCharacters(in: .whitespaces) }
    if !changed.isEmpty {
      HStack {
        Button("Save") {
          let values = changed.mapValues { $0.trimmingCharacters(in: .whitespaces) }
          edits = [:]
          Task { await model.saveSettings(values) }
        }
        .disabled(busy)
        Spacer()
      }
    }
  }

  // MARK: 9. Turn on, turn off, disconnect

  @ViewBuilder private func end(_ e: Extension) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { endButtons(e); Spacer(minLength: 0) }
      VStack(alignment: .leading, spacing: 6) { endButtons(e) }
    }
  }

  @ViewBuilder private func endButtons(_ e: Extension) -> some View {
    if e.offers(Extension.Action.on) { Button("Turn On") { Task { await model.setOn(true) } }.disabled(busy) }
    if e.offers(Extension.Action.off) { Button("Turn Off…") { turningOff = true }.disabled(busy) }
    ForEach(e.accounts) { a in
      Button(e.accounts.count > 1 ? String(localized: "Disconnect \(a.name.isEmpty ? a.label : a.name)…") : String(localized: "Disconnect…"),
             role: .destructive) { disconnecting = a }
        .disabled(busy)
    }
  }

  // MARK: Sending

  /// A token's or a form's values: taken from the form (which is empty from here on), then sent once.
  private func connect(_ way: SignIn.Way) {
    let values = entry.take(way.fields)
    let label = values["label"]
    Task { await model.signIn(way, values: values, label: label) { _ in } }
  }

  /// What a waiting sign-in asked for: taken from the form, then sent once.
  private func send(_ fields: [MoreConnector.Field]) {
    let values = entry.take(fields)
    Task { await model.sendInput(values) }
  }

  private func finish() {
    entry.clear()
    edits = [:]
    model.close()
    close()
  }
}
