import SwiftUI
import UniformTypeIdentifiers
import SuslikKit

// feature: connect.google_setup
/// The guided Google setup: one sheet, one step at a time, each with the one Google Cloud page it needs, what to do
/// there, and what Suslik could check of it (GoogleSetupFlow). Built from Settings' shared pieces (SecretsSheet,
/// SecretsBadge, ConnectProgress) like every Connections sheet.
///
/// The one way in, whoever opens it: `GoogleSetupRouter.shared.open(start:done:)` (Settings ▸ Connections ▸ Google, a
/// Data health row that needs Google, `suslik://settings/google-setup`, first-run setup), or this sheet itself where a
/// screen of its own shows it. `close` gets `.done` when the client is set, an account is linked and the live check
/// passed, `.skipped` when it closed before.
public struct GoogleSetupSheet: View {
  @State private var flow: GoogleSetupFlow
  let close: (GoogleSetupResult) -> Void
  @State private var clientId = SecretEntry()
  @State private var clientSecret = SecretEntry()
  @State private var macCode = ""
  @State private var picking = false
  @State private var copied: String?
  @Environment(\.scenePhase) private var scenePhase

  public init(connections: ConnectionsModel, start: GoogleSetup.Step? = nil, close: @escaping (GoogleSetupResult) -> Void) {
    let demo = connections.backend is DemoBackend
    let secrets = SecretsModel(backend: connections.backend, signer: demo ? DemoSigner.shared : MacKeySigner())
    // the demo has no Google: its pages are not opened (its link answers by itself)
    let opener: @MainActor @Sendable (URL) -> Void
    if demo { opener = { _ in } } else { opener = { u in Platform.open(u) } }
    let flow = GoogleSetupFlow(connections: connections, secrets: secrets, start: start, demoSetUpCode: demo ? DemoSecrets.code : nil,
                               cache: demo ? nil : GoogleSetupSheet.cache(connections.backend), open: opener)
    // feature: connect.google
    // The iPhone's consent page opens over the app (Safari would put the app, and the listener Google answers, in the
    // background); the Mac's in the browser.
    if !demo { flow.signInWindow = SignInBrowser.window() }
    _flow = State(initialValue: flow)
    self.close = close
  }

  /// For pictures and tests: a flow already at its step, the client's fields as typed.
  public init(flow: GoogleSetupFlow, typed: (id: String, secret: String)? = nil, close: @escaping (GoogleSetupResult) -> Void = { _ in }) {
    _flow = State(initialValue: flow)
    let id = SecretEntry(), secret = SecretEntry()
    if let typed { id.value = typed.id; secret.value = typed.secret }
    _clientId = State(initialValue: id)
    _clientSecret = State(initialValue: secret)
    self.close = close
  }

  /// The last answer of this server, for this account (no secret in it): Application Support/Suslik.
  public static func cache(_ backend: SectionsBackend) -> GoogleSetupCache {
    let dir = AppIdentity.current.supportDirectory
    let key = (backend as? GatewayClient)?.base.absoluteString ?? "server"
    return GoogleSetupCache(url: dir.appendingPathComponent("google-setup.json"), key: key)
  }

  private var s: GoogleSetup? { flow.setup }
  private var m: ConnectionsModel { flow.connections }

  public var body: some View {
    let (action, canAct) = self.action
    SecretsSheet(title: title, width: 540, action: action, canAct: canAct, act: act, closeTitle: closeTitle,
                 close: finish, back: flow.canGoBack ? (String(localized: "Back"), { flow.back() }) : nil) {
      if let p = flow.position {
        Text("Step \(p.n) of \(p.of)").font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("google step")
      }
      if flow.offline {
        Text("No connection to your server: showing what it said last. Steps that need it wait.")
          .font(.callout).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true).contrastProbe("google offline")
      }
      if s == nil {
        if let p = flow.loadProblem {
          Text(PlainText.flow(p.message)).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
        } else {
          HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(SecretsBadge.quietText) }
        }
      } else {
        switch flow.step {
        case .choose: choose
        case .personal, .client: client
        case .project, .consent, .publish, .apis: page
        case .link: link
        case .check: check
        case .setUpMac: setUpMac
        }
      }
    }
    .task { await flow.load() }
    .onChange(of: flow.step) { _, step in if step == .check { Task { await flow.runCheck() } } }
    // Back from the browser: what Google and the server did meanwhile.
    .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await flow.refresh() } } }
    #if os(macOS)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await flow.refresh() } }
    #endif
    .dropDestination(for: URL.self) { urls, _ in
      guard let u = urls.first, flow.step.givesClient, let d = try? Data(contentsOf: u) else { return false }
      flow.read(file: d, into: clientId, secret: clientSecret)
      return true
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { r in
      guard case .success(let u) = r else { return }
      let scoped = u.startAccessingSecurityScopedResource()
      defer { if scoped { u.stopAccessingSecurityScopedResource() } }
      if let d = try? Data(contentsOf: u) { flow.read(file: d, into: clientId, secret: clientSecret) }
    }
    // What he typed (the client, a code) does not outlive the sheet.
    .onDisappear { clientId.clear(); clientSecret.clear(); macCode = ""; flow.close() }
  }

  // MARK: the frame

  private var title: String {
    switch flow.step {
    case .choose: String(localized: "Connect Google")
    case .personal: String(localized: "Create Your Google App")
    case .project: String(localized: "Create a Project")
    case .consent: String(localized: "Set Up Google's Sign-In Screen")
    case .publish: String(localized: "Publish the App")
    case .client: String(localized: "Create the Client")
    case .apis: String(localized: "Turn On Gmail, Calendar and Contacts")
    case .link: String(localized: "Link Your Account")
    case .check: String(localized: "Check It Works")
    case .setUpMac: String(localized: "Set Up This Mac")
    }
  }

  @State private var path: GoogleSetup.Path = .personal
  /// The access whose Remove waits for his yes.
  @State private var removing: Removing?

  /// The step's one button at the bottom and whether it can be pressed: Next where Suslik checked the step, Done where
  /// only he can see it (the check at the end shows it), Save and Link Account where the step is that.
  private var action: (String?, Bool) {
    guard let s else { return (nil, true) }
    switch flow.step {
    case .choose: return (String(localized: "Continue"), true)
    case .personal, .client:
      if s.client.set && !replacing {
        return (String(localized: "Next"), s.done[flow.step] == true)
      }
      return (String(localized: "Save"), GoogleSetupFlow.canSave(id: clientId.value, secret: clientSecret.value) && !flow.working && !flow.offline)
    case .project, .consent, .publish, .apis: return (String(localized: "Done"), true)
    case .link:
      if showsForm { return (String(localized: "Link Account"), flow.canLink && !flow.offline) }
      return (String(localized: "Next"), flow.canGoOn)
    case .check: return (String(localized: "Finish"), !flow.checking)
    case .setUpMac: return (String(localized: "Set Up"), macCode.filter(\.isNumber).count == 6 && !flow.working)
    }
  }

  private var closeTitle: String? { flow.linkRunning ? String(localized: "Cancel") : String(localized: "Close") }

  private func act() {
    switch flow.step {
    case .choose: flow.choose(path)
    case .personal, .client:
      if s?.client.set == true && !replacing { flow.next() }
      else { Task { await flow.saveClient(id: clientId, secret: clientSecret); if flow.problem == nil { replacing = false } } }
    case .project, .consent, .publish, .apis: flow.next()
    case .link: if showsForm { flow.link() } else { flow.next() }
    case .check: finish()
    case .setUpMac:
      let c = macCode.filter(\.isNumber)
      macCode = ""
      Task { await flow.setUpMac(code: c, name: Platform.deviceName) }
    }
  }

  private func finish() {
    clientId.clear(); clientSecret.clear(); macCode = ""
    let result = flow.result
    flow.close()
    close(result)
  }

  // MARK: the steps

  @ViewBuilder private var choose: some View {
    Text("Suslik reads your Gmail, Calendar and Contacts through a Google app of your own. Making it takes a few pages in Google Cloud; this walks you through each one.")
      .fixedSize(horizontal: false, vertical: true).contrastProbe("choose intro")
    Text("How many Google accounts will you link?").fontWeight(.semibold)
    Picker("How many Google accounts will you link?", selection: $path) {
      VStack(alignment: .leading, spacing: 2) {
        Text("One account (recommended)")
        Text("Fastest. Google's Personal mode makes everything on one page. Only the account that sets it up can be linked.")
          .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("choose personal")
      }
      .padding(.bottom, 6)
      .tag(GoogleSetup.Path.personal)
      VStack(alignment: .leading, spacing: 2) {
        Text("Several accounts")
        Text("For example personal and work. A few more pages; any of your accounts can be linked.")
          .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("choose external")
      }
      .tag(GoogleSetup.Path.external)
    }
    .labelsHidden()
    #if os(macOS)
    .pickerStyle(.radioGroup)
    #else
    .pickerStyle(.inline)
    #endif
  }

  /// The step's Google Cloud page.
  @ViewBuilder private var openButton: some View {
    if s?.links.page(flow.step) != nil {
      Button { flow.openPage() } label: { Label("Open Google Cloud", systemImage: "arrow.up.right.square") }
        .controlSize(.large)
    }
  }

  /// The steps whose result Google lets no one see from here: what to do on the page.
  @ViewBuilder private var page: some View {
    switch flow.step {
    case .project:
      Text("Google Cloud keeps your Google app in a project. Sign in with your Google account, name the project anything (for example Suslik) and press Create.")
        .fixedSize(horizontal: false, vertical: true).contrastProbe("project text")
    case .consent:
      Text("Press Get started. App name: Suslik. User support email and contact email: your address. Audience: External. Agree, then Create.")
        .fixedSize(horizontal: false, vertical: true).contrastProbe("consent text")
    case .publish:
      Text("On the Audience page press Publish app and confirm. Until you do, Google ends every link after 7 days.")
        .fixedSize(horizontal: false, vertical: true).contrastProbe("publish text")
      if s?.testing == true {
        Text("An account was linked while the app was still in Testing: after publishing, link it again on the next steps.")
          .font(.callout).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true).contrastProbe("publish testing")
      }
    default:
      Text("One page turns on all three: Gmail, Google Calendar and People (your contacts). Check it shows your project, then press Enable.")
        .fixedSize(horizontal: false, vertical: true).contrastProbe("apis text")
    }
    openButton
    Text(flow.step == .apis ? "The check at the end shows whether each one is on." : "Google gives no way to check this from here; the check at the end does.")
      .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("page note")
  }

  @ViewBuilder private var client: some View {
    let desktop = s?.clientType == "desktop"
    if flow.step == .personal {
      Text(desktop
           ? "Sign in with the Google account you will link. On Google's page choose Desktop app, then Create."
           : "Sign in with the Google account you will link. On Google's page choose Web application, add the address below as an authorized redirect URI, then Create.")
        .fixedSize(horizontal: false, vertical: true).contrastProbe("client text")
    } else {
      Text(desktop
           ? "Application type: Desktop app. Name it Suslik, then Create."
           : "Application type: Web application. Name it Suslik, add the address below as an authorized redirect URI, then Create.")
        .fixedSize(horizontal: false, vertical: true).contrastProbe("client text")
    }
    openButton
    if let uris = s?.redirectUris, !uris.isEmpty { redirects(uris) }
    if s?.client.set == true && !replacing { clientSaved } else { clientForm }
  }

  private func redirects(_ uris: [GoogleSetup.RedirectURI]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(uris) { r in
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            // Whole, never cut: he may type it rather than paste it.
            Text(verbatim: r.uri).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
            if s?.client.set == true {
              switch r.state {
              case .ok: SecretsBadge(text: String(localized: "Added"), tone: .good, probe: "redirect ok")
              case .missing: SecretsBadge(text: String(localized: "Missing"), tone: .bad, probe: "redirect missing")
              case .unknown: EmptyView()
              }
            }
            Button(copied == r.uri ? String(localized: "Copied") : String(localized: "Copy")) {
              // A public address, never a secret: the plain pasteboard.
              Platform.copy(r.uri)
              copied = r.uri
            }
          }
          if !r.required {
            Text("Optional: for linking from a terminal.").font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("redirect optional")
          }
        }
      }
    }
    .padding(.vertical, 2)
  }

  @ViewBuilder private var clientForm: some View {
    Text("Copy the client ID and secret into the fields below, or choose the JSON file Google offers to download. Google shows the secret only once.")
      .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("client form note")
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
      GridRow {
        Text("Client ID").gridColumnAlignment(.trailing)
        TextField("Client ID", text: $clientId.value, prompt: Text(verbatim: "123…apps.googleusercontent.com")).labelsHidden()
          .textFieldStyle(.roundedBorder).autocorrectionDisabled()
      }
      GridRow {
        Text("Client secret")
        SecureField("Client secret", text: $clientSecret.value, prompt: Text(verbatim: "GOCSPX-…")).labelsHidden()
          .textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
      }
    }
    HStack(spacing: 8) {
      Button("Choose JSON File…") { picking = true }
      Text("or drop it here").font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("client drop")
      Spacer()
    }
    Group {
      if flow.working {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking Google about this client…").foregroundStyle(SecretsBadge.quietText) }
      } else if let p = flow.problem {
        Text(Self.words(p)).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).contrastProbe("client problem")
      } else if !clientId.value.isEmpty && !GoogleClientFile.validId(clientId.value.trimmingCharacters(in: .whitespacesAndNewlines)) {
        Text("A client ID ends with .apps.googleusercontent.com.").foregroundStyle(SecretsBadge.warnText)
      } else {
        Text("Save asks Google whether the two belong together, then keeps them on your server. It asks for Touch ID or your password.")
          .foregroundStyle(SecretsBadge.quietText)
      }
    }
    .font(.caption).fixedSize(horizontal: false, vertical: true).contrastProbe("client hint")
  }

  /// Use Another Client: the saved client's fields again (a new client replaces it once Google confirms it).
  @State private var replacing = false

  @ViewBuilder private var clientSaved: some View {
    HStack(spacing: 8) {
      SecretsBadge(text: String(localized: "Saved"), tone: .good, probe: "client saved")
      Text("Google knows this client.").foregroundStyle(SecretsBadge.quietText).contrastProbe("client saved text")
      Spacer()
      Button("Use Another Client…") { replacing = true }
    }
    if let r = s?.missingRedirect {
      Text("Add the redirect URI above to your client in Google Cloud (Clients ▸ your client ▸ Authorized redirect URIs), save there, then check again. Google can take a few minutes.")
        .font(.callout).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true).contrastProbe("client missing")
        .accessibilityLabel(Text(verbatim: r.uri))
      HStack(spacing: 8) {
        if let u = s?.links.clients { Button("Open Clients") { flow.openURL(u) } }
        Button("Check Again") { Task { await flow.checkRedirects() } }.disabled(flow.checking || flow.offline)
        if flow.checking { ProgressView().controlSize(.small) }
      }
    }
    if let p = flow.problem { Text(Self.words(p)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
  }

  // MARK: link

  /// The link form, unless an account is linked already and he did not ask for another.
  private var showsForm: Bool {
    let none = s?.accounts.isEmpty ?? true
    return (none || flow.adding) && !flow.linkRunning && m.login("google")?.state != .done
  }

  @ViewBuilder private var link: some View {
    @Bindable var flow = flow
    let accounts = s?.accounts ?? []
    if !accounts.isEmpty { linked(accounts) }
    if flow.linkRunning || [.done, .failed, .cancelled].contains(m.login("google")?.state) && !showsForm {
      ConnectProgress(login: m.login("google"), error: m.errors["google"], starting: String(localized: "Opening Google's page in your browser…"))
      if flow.linkRunning {
        Text(s?.via == .server ? "Google sends its answer to your server; this updates by itself." : "This updates by itself once Google answers.")
          .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("link waiting")
        if flow.consent != nil { Button("Open the Page Again") { flow.openConsent() } }
      }
    }
    if let p = flow.problem { Text(Self.words(p)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
    if showsForm {
      Text("Link Account opens Google's page in your browser. Sign in, allow what Suslik may see, and come back here.")
        .fixedSize(horizontal: false, vertical: true).contrastProbe("link text")
      if flow.path == .external { warning }
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text("Nickname")
          TextField("Nickname", text: $flow.label, prompt: Text("personal or work")).disabled(flow.relinking != nil).labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled()
        }
        Text(!flow.label.isEmpty && !flow.labelOK ? "Lowercase letters, digits and _, up to 16, not one you used already." : "It names the account on your server.")
          .font(.caption).foregroundStyle(!flow.label.isEmpty && !flow.labelOK ? SecretsBadge.warnText : SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("link hint")
      }
      GooglePermissionChoices(flow: flow)
    } else if !flow.linkRunning, !accounts.isEmpty {
      if flow.path == .external {
        HStack { Button("Link Another Account") { flow.linkAnother() }; Spacer() }
      } else if let first = accounts.first {
        Text("Personal mode lets in only the account that made the app (\(first.email.isEmpty ? first.label : first.email)). For more accounts, set up again with several accounts.")
          .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("link personal note")
      }
    }
  }

  /// What Google shows an app it has not reviewed, so the warning does not scare him off.
  @ViewBuilder private var warning: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label("Google will say \"Google hasn't verified this app\"", systemImage: "exclamationmark.shield").fontWeight(.semibold)
      Text("It is your own app, so this is expected. Click Advanced, then \"Go to Suslik (unsafe)\" (your app's name). Then tick what Suslik may see and press Continue.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("link warning")
    }
  }

  private func linked(_ accounts: [GoogleSetup.Account]) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(accounts) { a in
        VStack(alignment: .leading, spacing: 4) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            SecretsBadge(text: String(localized: "Linked"), tone: a.expiresAt > 0 ? .warn : .good, probe: "linked \(a.label)")
            Text(a.email.isEmpty ? a.label : a.email).fontWeight(.semibold).textSelection(.enabled).lineLimit(1)
            Text(verbatim: a.label).font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("linked label")
            Spacer(minLength: 4)
          }
          accesses(a)
        }
      }
      if flow.driveWorking { ProgressView().controlSize(.small) }
      if let e = m.errors[flow.driveKey] {
        Text(e).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
    .confirmationDialog(Text(removing.map { "Remove \(Self.name($0.access)) from \($0.email)?" } ?? ""),
                        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
      Button("Remove", role: .destructive) {
        guard let r = removing else { return }
        Task { await flow.change(r.access, on: false, account: r.label) }
      }
    } message: {
      if let r = removing { Text(Self.removeNote(r.access)) }
    }
  }

  // feature: connect.google_setup
  /// What the account lets Suslik do, a row each: its state, and Add or Remove (Remove asks first; the last of Gmail,
  /// Calendar and Contacts says why it stays). Unknown (linked before the server kept it): Link Again shows it.
  @ViewBuilder private func accesses(_ a: GoogleSetup.Account) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if a.parts == nil {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text("What this account allows is not known. Link it again to see.").font(.callout).foregroundStyle(SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe("access unknown")
          Spacer(minLength: 4)
          Button("Link Again") { flow.relink(a.label) }.controlSize(.small).disabled(!flow.canChangeAccess)
        }
      }
      ForEach(GoogleAccess.allCases) { x in
        if let state = GoogleAccess.state(x, of: a) { accessRow(x, state, a) }
      }
    }
    .padding(.leading, 12)
  }

  private func accessRow(_ x: GoogleAccess, _ state: GoogleAccess.State, _ a: GoogleSetup.Account) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(Self.name(x)).fixedSize(horizontal: false, vertical: true).frame(width: 200, alignment: .leading)
      switch state {
      case .on: SecretsBadge(text: String(localized: "Allowed"), tone: .good, probe: "access \(x.rawValue)")
      case .off: SecretsBadge(text: String(localized: "Not allowed"), tone: .off, probe: "access \(x.rawValue) off")
      case .readOnly: SecretsBadge(text: String(localized: "Read only"), tone: .warn, probe: "access \(x.rawValue) read")
      }
      Spacer(minLength: 4)
      if state == .readOnly {
        Button("Allow Full Access") { Task { await flow.change(x, on: true, account: a.label) } }.controlSize(.small)
      }
      if state == .off {
        Button("Add") { Task { await flow.change(x, on: true, account: a.label) } }.controlSize(.small)
      } else {
        Button("Remove…") {
          // The last Google part is not removed: the flow says why instead of asking.
          if GoogleAccess.refusal(removing: x, from: a) != nil { Task { await flow.change(x, on: false, account: a.label) } }
          else { removing = Removing(access: x, label: a.label, email: a.email.isEmpty ? a.label : a.email) }
        }
        .controlSize(.small)
      }
    }
    .disabled(!flow.canChangeAccess || (state == .off && x != .drive && GoogleAccess.linkBody(x, on: true, for: a) == nil))
  }

  struct Removing: Equatable { let access: GoogleAccess; let label: String; let email: String }

  // MARK: check

  @ViewBuilder private var check: some View {
    Text("Suslik asks Google, for each account, whether it accepts the link and whether each part answers.")
      .fixedSize(horizontal: false, vertical: true).contrastProbe("check text")
    if let c = s?.check {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(c.accounts) { row in
          VStack(alignment: .leading, spacing: 4) {
            Text(row.email.isEmpty ? row.label : row.email).fontWeight(.semibold).textSelection(.enabled)
            if !row.tokenOK {
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                SecretsBadge(text: String(localized: "Not linked"), tone: .bad, probe: "check token")
                Text(String(localized: "Google ended this link (access removed, or the 7-day limit of an app in Testing). Link it again.")).font(.callout).fixedSize(horizontal: false, vertical: true)
                  .help(row.tokenMessage)
              }
              Button("Link Again") { flow.relink(row.label) }.disabled(flow.offline)
            }
            ForEach(GoogleSetup.Part.allCases.filter { row.apis[$0] != nil }) { p in
              if let a = row.apis[p] {
                apiRow(p, a)
                // What to do about it: in the app's words (the server's sentence is English) for what the app knows,
                // the server's own for anything else.
                if let advice = advice(a) {
                  Text(advice).font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 88).contrastProbe("check message")
                }
              }
            }
          }
        }
      }
      .padding(.vertical, 2)
    }
    if s?.finished == true {
      Text("All set. Data Health shows your mail, calendar and contacts as they arrive in Suslik's memory.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("check done")
    }
    HStack(spacing: 8) {
      Button("Check Again") { Task { await flow.runCheck() } }.disabled(flow.checking || flow.offline)
      if flow.checking { ProgressView().controlSize(.small); Text("Asking Google…").font(.callout).foregroundStyle(SecretsBadge.quietText) }
      Spacer()
      if s?.finished == true { Button("Open Data Health") { if let u = URL(string: "suslik://memory") { Platform.open(u) }; finish() } }
    }
    if let p = flow.problem { Text(Self.words(p)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
  }

  /** What to do about an API that did not answer, or nil when it did. */
  private func advice(_ a: GoogleSetup.Check.API) -> String? {
    switch a.state {
    case .disabled: return String(localized: "Turn it on in your Google Cloud project, wait a minute, then check again.")
    case .noScope: return String(localized: "This account was linked without it: link it again with it ticked.")
    case .failed: return a.message.isEmpty ? nil : a.message
    default: return nil
    }
  }

  private func apiRow(_ p: GoogleSetup.Part, _ a: GoogleSetup.Check.API) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(Self.name(p)).frame(width: 80, alignment: .leading)
      switch a.state {
      case .ok:
        SecretsBadge(text: String(localized: "Works"), tone: .good, probe: "check \(p.rawValue)")
        Text(Self.count(p, a.count)).font(.callout).foregroundStyle(SecretsBadge.quietText).monospacedDigit().contrastProbe("check count")
      case .skipped:
        SecretsBadge(text: String(localized: "Not linked for it"), tone: .off, probe: "check \(p.rawValue) skipped")
      case .disabled:
        SecretsBadge(text: String(localized: "Turned off"), tone: .bad, probe: "check \(p.rawValue) off")
        if let u = a.fixUrl { Button("Turn It On") { flow.openURL(u) } }
      case .noScope:
        SecretsBadge(text: String(localized: "Not allowed"), tone: .warn, probe: "check \(p.rawValue) scope")
      case .failed:
        SecretsBadge(text: String(localized: "Failed"), tone: .bad, probe: "check \(p.rawValue) failed")
      }
      Spacer(minLength: 0)
    }
    .help(a.message)
  }

  @ViewBuilder private var setUpMac: some View {
    Text("Saving the client changes your server's secrets, which only a Mac you set up can do. Set this one up once: type the 6-digit code from your authenticator app.")
      .fixedSize(horizontal: false, vertical: true).contrastProbe("set up intro")
    TextField("Authenticator code", text: $macCode).textFieldStyle(.roundedBorder).font(.title3.monospacedDigit())
      .textContentType(.oneTimeCode).autocorrectionDisabled()
    if flow.working { ProgressView().controlSize(.small) }
    if let p = flow.problem { Text(Self.words(p)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
  }

  // MARK: words

  static func name(_ p: GoogleSetup.Part) -> String {
    switch p {
    case .gmail: String(localized: "Gmail")
    case .calendar: String(localized: "Calendar")
    case .contacts: String(localized: "Contacts")
    }
  }

  static func name(_ x: GoogleAccess) -> String {
    switch x {
    case .calendar: String(localized: "Calendar")
    case .contacts: String(localized: "Contacts")
    case .gmail: String(localized: "Gmail (read)")
    case .drafts: String(localized: "Gmail drafts and events")
    case .triage: String(localized: "Archive and mark mail read")
    case .drive: String(localized: "Google Drive")
    }
  }

  /// What Remove does, in the question before it.
  static func removeNote(_ x: GoogleAccess) -> String {
    x == .drive ? String(localized: "Suslik stops using this account's Drive. What it already remembers stays. You can add it again anytime.")
      : String(localized: "Google's page opens to link this account again without it. What Suslik already remembers stays.")
  }

  static func count(_ p: GoogleSetup.Part, _ n: Int) -> String {
    switch p {
    case .gmail: String(localized: "\(n) mails")
    case .calendar: String(localized: "\(n) calendars")
    case .contacts: String(localized: "\(n) contacts")
    }
  }

  static func words(_ p: GoogleSetupFlow.Problem) -> String {
    switch p {
    case .notAClientFile: String(localized: "That is not a Google client file. Download it again from Google Cloud (Clients ▸ your client).")
    case .notConfirmed: String(localized: "Not saved: it was not confirmed. Try again.")
    case .refused(let m): m.isEmpty ? String(localized: "Your server did not take it. Try again.") : KeyNames.words(in: m)
    case .couldNotCheck: String(localized: "Could not check; try again.")
    case .linkTimedOut: String(localized: "Google's answer did not arrive. Link again.")
    case .lastPart(let p): String(localized: "\(name(p)) stays: an account is linked for at least one of Gmail, Calendar and Contacts. Add another first.")
    }
  }
}

// feature: connect.google_setup
/// The guided Google setup in every state worth a look, each on a demo server of its own: the captures
/// (`--captures google-setup`) and GoogleSetupSnapshotTests draw the same list.
@MainActor
public enum GoogleSetupPictures {
  public struct Shot { public let name: String; public let view: AnyView }
  static let id = "123456789012-abcdefghijklmnop.apps.googleusercontent.com"


  /// A flow on the demo in a known state, at [start] (or where it opens by itself).
  static func flow(_ demo: DemoBackend, fast: Double = 60, start: GoogleSetup.Step? = nil) async -> GoogleSetupFlow {
    let m = ConnectionsModel(backend: demo, fast: fast, slow: 60)
    await m.load()
    let f = GoogleSetupFlow(connections: m, secrets: SecretsModel(backend: demo, signer: DemoSigner.shared), start: start,
                            demoSetUpCode: DemoSecrets.code) { _ in }
    await f.load()
    return f
  }

  public static func shots() async -> [Shot] {
    var out: [Shot] = []
    func add(_ name: String, _ f: GoogleSetupFlow, typed: (String, String)? = nil) {
      out.append(Shot(name: name, view: AnyView(GoogleSetupSheet(flow: f, typed: typed.map { (id: $0.0, secret: $0.1) }))))
    }
    /// A demo server of its own for each picture (the sheet reads it again when drawn).
    func demo(fresh: Bool = true, path: String = "personal", accounts: [String] = [], redirectMissing: Bool = false, testing: Bool = false,
              calendarOff: Bool = false, checked: Bool = false) async -> DemoBackend {
      let d = DemoBackend(wordDelay: 0)
      await d.demoGoogleSetup(fresh: fresh, path: path, accounts: accounts, redirectMissing: redirectMissing, testing: testing,
                              calendarOff: calendarOff, checked: checked)
      return d
    }

    // A new server: the choice, then the one-account way.
    add("01-choose", await flow(await demo()))
    let personal = await flow(await demo())
    personal.choose(.personal)
    add("02-personal", personal)
    let typed = await flow(await demo())
    typed.choose(.personal)
    add("03-personal-typed", typed, typed: (id, "GOCSPX-x9Qa7rT2"))
    add("04-personal-redirect-missing", await flow(await demo(fresh: false, redirectMissing: true)))
    add("05-personal-saved", await flow(await demo(fresh: false), start: .personal))
    add("06-apis", await flow(await demo(fresh: false), start: .apis))
    add("07-link", await flow(await demo(fresh: false), start: .link))
    let waiting = await flow(await demo(fresh: false), start: .link)
    waiting.link()
    for _ in 0..<100 where waiting.consent == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
    add("08-link-waiting", waiting)
    add("09-link-done", await flow(await demo(fresh: false, accounts: ["personal"]), start: .link))
    add("10-check-ok", await flow(await demo(fresh: false, accounts: ["personal"], checked: true), start: .check))
    add("11-check-calendar-off", await flow(await demo(fresh: false, accounts: ["personal"], calendarOff: true, checked: true), start: .check))

    // Several accounts: the External way.
    let ext = await flow(await demo())
    ext.choose(.external)
    add("12-project", ext)
    let consent = await flow(await demo())
    consent.choose(.external); consent.next()
    add("13-consent", consent)
    let publish = await flow(await demo())
    publish.choose(.external); publish.next(); publish.next()
    add("14-publish", publish)
    let client = await flow(await demo())
    client.choose(.external); client.next(); client.next(); client.next()
    add("15-client", client)
    add("16-publish-testing", await flow(await demo(fresh: false, path: "external", accounts: ["personal"], testing: true), start: .publish))
    add("17-link-external", await flow(await demo(fresh: false, path: "external"), start: .link))
    add("18-link-two", await flow(await demo(fresh: false, path: "external", accounts: ["personal", "work"]), start: .link))
    add("19-check-two", await flow(await demo(fresh: false, path: "external", accounts: ["personal", "work"], checked: true), start: .check))

    // A Mac never set up for signed changes: set up first, then its client is saved.
    let other = await demo()
    let m = ConnectionsModel(backend: other, fast: 60, slow: 60)
    let mac = GoogleSetupFlow(connections: m, secrets: SecretsModel(backend: other, signer: DemoSigner.shared), demoSetUpCode: nil) { _ in }
    await mac.load()
    mac.choose(.personal)
    let i = SecretEntry(), sec = SecretEntry()
    i.value = id; sec.value = "GOCSPX-right"
    await mac.saveClient(id: i, secret: sec)
    add("20-set-up-mac", mac)
    out += await accessShots()
    return out
  }

  // feature: connect.google_setup
  /// The Google page's accesses: two accounts (one with full Drive and drafts, one with read-only Drive and Calendar
  /// only), an account linked before the server kept its parts, and the last part refused.
  public static func accessShots() async -> [Shot] {
    var out: [Shot] = []
    func demo(unknown: Bool = false) async -> DemoBackend {
      let d = DemoBackend(wordDelay: 0)
      await d.demoGoogleSetup(fresh: false, path: "external", accounts: ["personal", "work"], drive: ["personal": "full", "work": "read"],
                              parts: ["work": ["calendar"]], actions: ["personal"], partsUnknown: unknown ? ["work"] : [])
      return d
    }
    out.append(Shot(name: "21-accesses", view: AnyView(GoogleSetupSheet(flow: await flow(await demo(), start: .link), typed: nil))))
    out.append(Shot(name: "22-accesses-unknown", view: AnyView(GoogleSetupSheet(flow: await flow(await demo(unknown: true), start: .link), typed: nil))))
    let last = await flow(await demo(), start: .link)
    await last.change(.calendar, on: false, account: "work")
    out.append(Shot(name: "23-accesses-last-part", view: AnyView(GoogleSetupSheet(flow: last, typed: nil))))
    // Gmail and Calendar for the assistant: the server's row with its three switches (one on, two off).
    let d = DemoBackend(wordDelay: 0)
    await d.demoGoogleSetup(fresh: false, accounts: ["personal"])
    await d.demoGoogleAssistant()
    let m = ConnectionsModel(backend: d, fast: 60, slow: 60)
    await m.load()
    out.append(Shot(name: "24-assistant-switches", view: AnyView(MoreConnectorSheet(id: "google-assistant", model: m, close: {}))))
    return out
  }

}

// feature: connect.google_setup
/// The one way to open the guided Google setup from anywhere (Settings ▸ Connections' Google row, a Data health card,
/// `suslik://settings/google-setup`, first-run setup): the app's Connections page shows `request` as its sheet, and the
/// app sets `show` to bring that page up.
@MainActor @Observable
public final class GoogleSetupRouter {
  public static let shared = GoogleSetupRouter()
  /// The setup asked for; nil when it is not open.
  public var request: GoogleSetupRequest?
  /// Brings the page that shows the setup to the front (the Mac: Settings ▸ Connections).
  @ObservationIgnored public var show: (() -> Void)?

  /// [start] a step (`.link` to add an account) or nil for where he is; [done] is told `.done` (set up, linked and
  /// checked) or `.skipped` (closed before that; what was done stays on the server) when it closes. Asked again while
  /// it is open (Google's page sends him back with the link), it stays as it is.
  public func open(start: GoogleSetup.Step? = nil, done: @escaping (GoogleSetupResult) -> Void = { _ in }) {
    if request == nil { request = GoogleSetupRequest(start: start, done: done) }
    show?()
  }
}

/// A request to show the guided Google setup, with who is told how it ended.
public struct GoogleSetupRequest: Identifiable {
  public let id = UUID()
  public let start: GoogleSetup.Step?
  public let done: (GoogleSetupResult) -> Void
}

// feature: connect.google_setup
struct GooglePermissionChoices: View {
  @Bindable var flow: GoogleSetupFlow

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      ForEach(GoogleSetup.Part.allCases) { part in
        Toggle(GoogleSetupSheet.name(part), isOn: Binding(get: { flow.parts.contains(part) }, set: { on in
          if on { flow.parts.insert(part) } else { flow.parts.remove(part) }
        }))
      }
      if flow.relinking == nil {
        Toggle("Google Drive (full access)", isOn: $flow.drive)
      }
      Toggle("Create drafts and calendar events", isOn: Binding(
        get: { flow.supportsActions && flow.actions }, set: { flow.actions = $0 }
      )).disabled(!flow.supportsActions)
      Toggle("Archive mail and mark it read", isOn: Binding(
        get: { flow.parts.contains(.gmail) && flow.triage }, set: { flow.triage = $0 }
      )).disabled(!flow.parts.contains(.gmail))
    }
    .choiceToggle()
  }
}
