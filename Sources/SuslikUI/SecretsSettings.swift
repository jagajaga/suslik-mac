import SwiftUI
import SuslikKit

// feature: settings.secrets
// feature: secrets.keys
/// Settings ▸ Secrets (owner only): what the gateway's secrets web panel shows and changes, in five pages as the web
/// panel groups them: API keys, Google accounts, Slack workspaces, the assistant's requests (self-administration) and
/// payments. Every change is signed by this device's key right after Touch ID, Face ID or the passcode/password (MacKey);
/// the bar at the bottom says what the server answered, word for word, and follows the apply. Typed values live only in
/// the sheet that sends them and are cleared when it closes.
///
/// One screen for both apps: on the Mac a segmented control over the page; on the iPhone a list of the pages, each
/// pushed as its own screen (SecretsPageScreen).
///
/// Built from the shared pieces below only (SecretsBadge, SecretKeyRow, SecretsSheet, SecretsStatusBar inside the
/// standard grouped Form): SecretsComponentGuardTests fails when a page draws its own.
public struct SecretsSettings: View {
  @State private var model: SecretsModel
  @State private var page: SecretsPage = .keys
  @State private var sheet: SecretsSheetKind?
  @State private var confirm: SecretsConfirm?

  public init(backend: Backend, signer: SecretsSigner = MacKeySigner()) {
    _model = State(initialValue: SecretsModel(backend: backend, signer: signer))
  }

  /// For pictures and tests: a model already loaded, on [page].
  public init(model: SecretsModel, page: SecretsPage) {
    _model = State(initialValue: model)
    _page = State(initialValue: page)
  }

  @Bindable private var focus = SecretsFocus.shared

  public var body: some View {
    let pages = SecretsPage.shown(model.overview)
    #if os(macOS)
    VStack(spacing: 0) {
      // A server that publishes API keys only (one set up from the setup page) has no pages to pick from.
      if pages.count > 1 {
        Picker("Page", selection: $page) {
          ForEach(pages) { p in Text(p.title(model)).tag(p) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .padding(.top, 14).padding(.bottom, 2)
      }
      Form {
        if model.overview != nil {
          SecretsPageContent(page: pages.contains(page) ? page : .keys, model: model, sheet: $sheet, confirm: $confirm)
        } else {
          SecretsLoadRow(problem: model.loadProblem) { Task { await model.load() } }
        }
      }
      .formStyle(.grouped)
    }
    .secretsChrome(model: model, sheet: $sheet, confirm: $confirm)
    .task { await model.load() }
    .onDisappear { model.stop() }
    // feature: connect.list
    // A connection that needs a key opens it here (SecretsFocus, from SettingsRouter.openSecret): its page, its Set sheet.
    .onChange(of: model.overview) { _, _ in openRequested() }
    .onChange(of: focus.key) { _, _ in openRequested() }
    .onChange(of: focus.page) { _, _ in openRequested() }
    .onAppear { openRequested() }
    #else
    // The iPhone: the pages as a list, as its Settings lists its pages; each opens as a screen of its own.
    Form {
      if model.overview != nil {
        Section {
          ForEach(pages) { p in
            NavigationLink(value: p) {
              LabeledContent {
                Text(p.summary(model))
              } label: {
                // The waiting requests are counted beside it.
                Label(p == .approvals ? String(localized: "Requests") : p.title(model), systemImage: p.symbol)
              }
            }
          }
        } footer: {
          Text(SecretsWords.listFooter).font(.caption).foregroundStyle(SecretsBadge.quietText)
        }
      } else {
        SecretsLoadRow(problem: model.loadProblem) { Task { await model.load() } }
      }
    }
    .navigationTitle(String(localized: "Secrets"))
    .navigationBarTitleDisplayMode(.inline)
    .navigationDestination(for: SecretsPage.self) { p in SecretsPageScreen(model: model, page: p) }
    .refreshable { await model.load() }
    .task { await model.load() }
    #endif
  }
}

/// The page [page] of the pane, inside a Form.
struct SecretsPageContent: View {
  let page: SecretsPage
  let model: SecretsModel
  @Binding var sheet: SecretsSheetKind?
  @Binding var confirm: SecretsConfirm?

  var body: some View {
    switch page {
    case .keys: SecretsKeysPage(model: model, sheet: $sheet, confirm: $confirm)
    case .google: SecretsGooglePage(model: model, sheet: $sheet, confirm: $confirm)
    case .slack: SecretsSlackPage(model: model, sheet: $sheet, confirm: $confirm)
    case .approvals: SecretsApprovalsPage(model: model, sheet: $sheet, confirm: $confirm)
    case .payments: SecretsPaymentsPage(model: model, sheet: $sheet, confirm: $confirm)
    }
  }
}

#if os(iOS)
/// One page of the pane on the iPhone, pushed from the list: its own sheets, questions and answer bar, over the model
/// the list loaded.
struct SecretsPageScreen: View {
  let model: SecretsModel
  let page: SecretsPage
  @State private var sheet: SecretsSheetKind?
  @State private var confirm: SecretsConfirm?
  @Bindable private var focus = SecretsFocus.shared

  var body: some View {
    Form {
      if model.overview != nil {
        SecretsPageContent(page: page, model: model, sheet: $sheet, confirm: $confirm)
      } else {
        SecretsLoadRow(problem: model.loadProblem) { Task { await model.load() } }
      }
    }
    .navigationTitle(page.title(model))
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await model.load() }
    .secretsChrome(model: model, sheet: $sheet, confirm: $confirm)
    // feature: connect.list
    // A key asked for by a link (suslik://settings/secrets-key-<KEY>) or a connection: its Set sheet, on API Keys.
    .onChange(of: model.overview) { _, _ in openRequestedKey() }
    .onChange(of: focus.key) { _, _ in openRequestedKey() }
    .onAppear { openRequestedKey() }
  }

  private func openRequestedKey() {
    guard page == .keys, let k = focus.key, let o = model.overview, sheet == nil else { return }
    focus.key = nil
    if let s = o.settable(k), s.kind == "secret" { sheet = .setKey(s) }
  }
}
#endif

extension SecretsSettings {
  /// Opens what a link or a connection asked for, once the keys are read: a page, or a key on the API Keys page with its
  /// Set sheet (when this server lists it, or it is a WhatsApp phone's key it does not list yet; otherwise the page alone).
  private func openRequested() {
    guard let o = model.overview, sheet == nil else { return }
    if let p = focus.page {
      focus.page = nil
      if SecretsPage.shown(o).contains(p) { page = p }
    }
    guard let k = focus.key else { return }
    focus.key = nil
    page = .keys
    if let s = o.settable(k), s.kind == "secret" { sheet = .setKey(s) }
  }
}

/// What the pane is asked to open by a link (suslik://settings/secrets-payments, …/secrets-key-<KEY>) or by a connection
/// that needs a key; the pane clears it once it has.
@MainActor @Observable public final class SecretsFocus {
  public static let shared = SecretsFocus()
  /// A key whose Set sheet opens on API Keys.
  public var key: String?
  /// A page to show.
  public var page: SecretsPage?
}

extension View {
  /// What every page of the pane has around it: the answer bar at the bottom, the sheets and the questions, setting
  /// this device up when a change needed it, and reading again when the app is back in front (from Google's or
  /// Slack's sign-in in the browser).
  func secretsChrome(model: SecretsModel, sheet: Binding<SecretsSheetKind?>, confirm: Binding<SecretsConfirm?>) -> some View {
    self
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if let s = model.status { SecretsStatusBar(status: s, overview: model.overview) { model.dismissStatus() } }
      }
      // Back from Google's or Slack's sign-in in the browser: read what the host did.
      .onReceive(NotificationCenter.default.publisher(for: Platform.didBecomeActive)) { _ in Task { await model.load() } }
      .onChange(of: model.wantsEnrollment) { _, want in
        if want { model.wantsEnrollment = false; sheet.wrappedValue = .setUp }
      }
      .sheet(item: sheet) { kind in SecretsSheetContent(kind: kind, model: model) { sheet.wrappedValue = nil } }
      .confirmationDialog(confirm.wrappedValue?.title ?? "", isPresented: Binding(get: { confirm.wrappedValue != nil }, set: { if !$0 { confirm.wrappedValue = nil } }),
                          presenting: confirm.wrappedValue) { c in
        Button(c.button, role: c.destructive ? .destructive : nil) { c.action() }
      } message: { c in
        if let m = c.message { Text(m) }
      }
  }
}

extension View {
  /// Second-rank words (a footer, a row's details): the system's secondary on the Mac; on the iPhone the darker quiet
  /// grey, as a list's footer is already grey and the secondary over it read faint.
  @ViewBuilder func quietWords() -> some View {
    #if os(macOS)
    foregroundStyle(.secondary)
    #else
    foregroundStyle(SecretsBadge.quietText)
    #endif
  }
}

/// The words of the pane that depend on the device: the Mac's Touch ID or password, the iPhone's Face ID (or Touch
/// ID) or passcode.
enum SecretsWords {
  /// [mac] on the Mac, [phone] on the iPhone.
  static func pick(_ mac: String, _ phone: String) -> String {
    #if os(macOS)
    mac
    #else
    phone
    #endif
  }

  /// "Touch ID or your password" on the Mac; on the iPhone what it has: "Face ID or your passcode".
  @MainActor static var unlock: String { MacKey.unlockWords }

  #if os(iOS)
  @MainActor static var listFooter: String {
    String(localized: "Every change is signed on this iPhone after \(unlock), and your server checks it. Values are write-only: the server shows only whether a key is set and its last 4 characters.")
  }
  #endif
}

public enum SecretsPage: String, CaseIterable, Identifiable, Sendable {
  case keys, google, slack, approvals, payments
  public var id: String { rawValue }

  /// The server's name for the page in the overview's `only`.
  var published: String { self == .approvals ? "selfadmin" : rawValue }

  /// The pages the server publishes (all of them unless its overview says `only`); API Keys always.
  public static func shown(_ o: SecretsOverview?) -> [SecretsPage] {
    allCases.filter { $0 == .keys || o?.publishes($0.published) != false }
  }

  /// The page a suslik://settings/<page> link names, nil for the pane itself (`secrets`, `secure…`): `secrets-keys`,
  /// `secrets-google`, `secrets-slack`, `secrets-requests` (or `-approvals`, `-selfadmin`), `secrets-payments` (or
  /// `-pay`, `-card`); `secrets-key-<KEY>` is API Keys.
  public init?(link page: String) {
    let p = page.lowercased()
    guard p.hasPrefix("secrets-") else { return nil }
    let rest = p.dropFirst("secrets-".count)
    if rest.hasPrefix("key-") { self = .keys; return }
    switch rest {
    case "keys", "api-keys": self = .keys
    case "google": self = .google
    case "slack": self = .slack
    case "requests", "approvals", "selfadmin": self = .approvals
    case "payments", "pay", "card": self = .payments
    default: return nil
    }
  }

  @MainActor public func title(_ model: SecretsModel) -> String {
    switch self {
    case .keys: String(localized: "API Keys")
    case .google: String(localized: "Google")
    case .slack: String(localized: "Slack")
    case .approvals:
      // What waits for him shows on the tab itself.
      (model.selfAdmin?.pending.count ?? 0) > 0 ? String(localized: "Requests (\(model.selfAdmin?.pending.count ?? 0))") : String(localized: "Requests")
    case .payments: String(localized: "Payments")
    }
  }

  /// The page's symbol in the iPhone's list.
  var symbol: String {
    switch self {
    case .keys: "key"
    case .google: "envelope"
    case .slack: "number"
    case .approvals: "checkmark.shield"
    case .payments: "creditcard"
    }
  }

  /// The page's state in a few words, beside it in the iPhone's list: "2 required not set", "3 linked", "On".
  @MainActor func summary(_ model: SecretsModel) -> String {
    guard let o = model.overview else { return "" }
    switch self {
    case .keys:
      let missing = o.apiKeys.filter { $0.required && !$0.set }.count
      return missing > 0 ? String(localized: "\(missing) required not set") : String(localized: "All set")
    case .google:
      let n = o.google.accounts.filter(\.linked).count
      return n == 0 ? String(localized: "None") : String(localized: "\(n) linked")
    case .slack:
      let n = o.slack.workspaces.filter(\.linked).count
      return n == 0 ? String(localized: "None") : String(localized: "\(n) linked")
    case .approvals:
      guard let sa = model.selfAdmin, sa.published else { return "" }
      if sa.locked { return String(localized: "Locked") }
      return sa.pending.isEmpty ? (sa.enabled ? String(localized: "On") : String(localized: "Off")) : String(localized: "\(sa.pending.count) waiting")
    case .payments:
      guard let p = model.payments, p.published else { return "" }
      return p.enabled ? String(localized: "On") : String(localized: "Off")
    }
  }
}

/// A destructive or important step, asked about first.
struct SecretsConfirm: Identifiable {
  let id = UUID()
  var title: String
  var message: String?
  var button: String
  var destructive = true
  var action: () -> Void
}

/// The sheets of the pane.
enum SecretsSheetKind: Identifiable {
  case setUp
  case setKey(SecretKey)
  case addSlack
  case card
  case diff(SelfAdminView.Pending)
  case shot(SelfAdminView.Pending)

  var id: String {
    switch self {
    case .setUp: "setup"
    case .setKey(let k): "key:" + k.key
    case .addSlack: "add-workspace"
    case .card: "card"
    case .diff(let p): "diff:" + p.id
    case .shot(let p): "shot:" + p.id
    }
  }
}

// MARK: - Shared pieces

/// One key of the server, wherever it is listed (API keys, a Google account's client, a Slack workspace): its name,
/// set or not, required, its description, the last 4 characters, when and from where it last changed, and whether
/// saving it restarts the assistant.
struct SecretKeyRow: View {
  let secret: SecretKey
  /// What the row is called instead of the key's name (a Slack workspace's "User OAuth Token"); the name shows below.
  var title: String?
  let change: () -> Void
  let clear: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      SecretsActionRow(alignment: .firstTextBaseline, spacing: 8, minLength: 8) {
        // What it is called, never its variable name.
        Text(title ?? secret.name).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        SecretsBadge(text: secret.set ? String(localized: "Set") : String(localized: "Not set"), tone: secret.set ? .good : .off)
        if secret.required && !secret.set { SecretsBadge(text: String(localized: "Required"), tone: .bad) }
      } actions: {
        Button(secret.set ? "Change…" : "Set…", action: change)
          .disabled(secret.kind == "google_token")
          .help(secret.kind == "google_token" ? String(localized: "A Google token is made by signing in: use Re-login.") : "")
        if secret.set { Button("Clear…", action: clear) }
      }
      if !secret.shownDescription.isEmpty {
        // Whole: the owner wrote these (where to get the key, its format); cut, they lose the part that matters.
        Text(secret.shownDescription).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      let meta = SecretKeyRow.meta(secret)
      if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }
    .padding(.vertical, 2)
  }

  /// "current ····x9Qa · changed 19 Nov 2026, 09:12 from app:Pixel 9 · saving restarts nothing". Most keys restart the
  /// assistant: the section says so once, and the row says only when one does not.
  static func meta(_ s: SecretKey) -> String {
    var parts: [String] = []
    if s.set, let l = s.last4 { parts.append(String(localized: "current ····\(l)")) }
    if let at = s.changedAt {
      let when = When.dateTime(Date(timeIntervalSince1970: at))
      parts.append(s.changedBy.map { String(localized: "changed \(when) from \($0)") } ?? String(localized: "changed \(when)"))
    }
    if !s.restartsAssistant { parts.append(String(localized: "saving restarts nothing")) }
    return parts.joined(separator: " · ")
  }
}

/// A row's words and its buttons: side by side on the Mac (the words, room, the buttons); on the iPhone the buttons on a
/// line of their own under the words, as borderless buttons (a list row with several buttons presses them all at a tap),
/// wrapping under each other when even that line is too narrow.
struct SecretsActionRow<Lead: View, Actions: View>: View {
  var alignment: VerticalAlignment = .center
  var spacing: CGFloat?
  /// The room between the words and the buttons on the Mac (nil: the system's).
  var minLength: CGFloat?
  @ViewBuilder let lead: Lead
  @ViewBuilder let actions: Actions

  var body: some View {
    #if os(macOS)
    HStack(alignment: alignment, spacing: spacing) {
      lead
      Spacer(minLength: minLength)
      actions
    }
    #else
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: alignment, spacing: spacing) { lead }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 20) { actions }
        VStack(alignment: .leading, spacing: 10) { actions }
      }
      .buttonStyle(.borderless)
    }
    #endif
  }
}

// feature: secrets.apply_status
/// The answer to the last change, word for word, and its apply on the server (staged → applying → applied/failed).
struct SecretsStatusBar: View {
  let status: SecretsModel.Status
  /// The keys' names.
  var overview: SecretsOverview?
  let dismiss: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Group {
        if status.working { ProgressView().controlSize(.small) }
        else { Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(failed ? .red : .green) }
      }
      .frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        Text(KeyNames.words(in: status.message) { overview?.name(of: $0) ?? KeyNames.name(key: $0) }).foregroundStyle(failed ? Color.red : Color.primary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if let a = status.apply {
          Text(SecretsStatusBar.applyLine(a, overview)).font(.caption).foregroundStyle(a.failed ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
      }
      Spacer(minLength: 8)
      if !status.working {
        Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help(String(localized: "Hide"))
      }
    }
    .font(.callout)
    .padding(.horizontal, 20).padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
  }

  private var failed: Bool { !status.ok || status.apply?.failed == true }

  /// "Applied: Test key · applied (nothing restarted)": the keys by what they are called ([overview]'s names).
  static func applyLine(_ a: ApplyState, _ overview: SecretsOverview? = nil) -> String {
    let state: String = switch a.state {
    case "staged": String(localized: "Waiting for the server")
    case "applying": String(localized: "Applying")
    case "applied": String(localized: "Applied")
    case "failed": String(localized: "Not applied")
    case "rejected": String(localized: "Refused")
    default: a.state
    }
    let keys = a.keys.map { overview?.name(of: $0) ?? KeyNames.name(key: $0) }.joined(separator: ", ")
    return [keys.isEmpty ? state : "\(state): \(keys)", KeyNames.words(in: a.message)].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

/// While the pane loads, or why it could not.
struct SecretsLoadRow: View {
  let problem: SecretsProblem?
  let retry: () -> Void
  var body: some View {
    if let problem {
      HStack {
        Label(problem.message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        Spacer()
        if problem != .unavailable { Button("Try Again", action: retry) }
      }
    } else {
      HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
    }
  }
}

// MARK: - Sheets

struct SecretsSheetContent: View {
  let kind: SecretsSheetKind
  let model: SecretsModel
  let close: () -> Void

  var body: some View {
    switch kind {
    case .setUp: SetUpMacSheet(model: model, close: close)
    case .setKey(let k): SetKeySheet(secret: k, model: model, close: close)
    case .addSlack: AddSlackSheet(model: model, close: close)
    case .card: CardSheet(model: model, close: close)
    case .diff(let p): DiffSheet(pending: p, model: model, close: close)
    case .shot(let p): ShotSheet(pending: p, model: model, close: close)
    }
  }
}

/// Once per Mac: the 6-digit code of his authenticator sets this Mac's key up on the server.
struct SetUpMacSheet: View {
  let model: SecretsModel
  let close: () -> Void
  @State private var code = ""

  var body: some View {
    let digits = code.filter(\.isNumber)
    SecretsSheet(title: SecretsWords.pick(String(localized: "Set Up This Mac"), String(localized: "Set Up This iPhone")), action: String(localized: "Set Up"),
                 canAct: digits.count == 6 && !model.busy, act: {
      let c = digits
      code = ""
      Task {
        let reason = SecretsWords.pick(String(localized: "set up this Mac for changes to your secrets"), String(localized: "set up this iPhone for changes to your secrets"))
        if await model.enroll(code: c, name: Platform.deviceName, reason: reason) != .cancelled { close() }
      }
    }, close: { code = ""; close() }) {
      Text(SecretsWords.pick(
        String(localized: "Type the 6-digit code from your authenticator app (the same one the web panel asks for). This Mac then makes its own key in its Secure Enclave; after that every change asks for Touch ID or your password, and your server checks it."),
        String(localized: "Type the 6-digit code from your authenticator app (the same one the web panel asks for). This iPhone then makes its own key in its Secure Enclave; after that every change asks for \(SecretsWords.unlock), and your server checks it.")))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      TextField("Authenticator code", text: $code).textFieldStyle(.roundedBorder).font(.title3.monospacedDigit())
        .textContentType(.oneTimeCode).autocorrectionDisabled().codeField()
      Text("Five wrong codes in a row block approvals until they are unlocked on the server.").font(.caption).foregroundStyle(.secondary)
    }
  }
}

/// A new value for one key, typed into a secure field: checked as he types, sent once, cleared when the sheet closes.
struct SetKeySheet: View {
  let secret: SecretKey
  let model: SecretsModel
  let close: () -> Void
  @State private var entry = SecretEntry()

  var body: some View {
    let verdict = SecretFormat.check(ConnectFormat.secretValue(key: secret.key, entry.value), pattern: secret.pattern)
    SecretsSheet(title: secret.name, action: String(localized: "Save"), canAct: verdict == .ok && !model.busy,
                 act: save, close: { entry.clear(); close() }) {
      if !secret.shownDescription.isEmpty {
        Text(secret.shownDescription).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
      SecureField(secret.set ? "New value (replaces the current one)" : "Value", text: $entry.value)
        .textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
      Group {
        switch verdict {
        case .unusable: Text("That value cannot be saved (too long, or with control characters).").foregroundStyle(.red)
        case .mismatch: Text("Does not look right: \(secret.hint)").foregroundStyle(.orange)
        default: if !secret.hint.isEmpty { Text(secret.hint).foregroundStyle(.secondary) }
        }
      }
      .font(.callout).fixedSize(horizontal: false, vertical: true)
      Text(secret.restartsAssistant
           ? SecretsWords.pick(String(localized: "Saving restarts the assistant (about a minute). The value is sent once, signed on this Mac, and never shown again."),
                               String(localized: "Saving restarts the assistant (about a minute). The value is sent once, signed on this iPhone, and never shown again."))
           : SecretsWords.pick(String(localized: "Saving restarts nothing. The value is sent once, signed on this Mac, and never shown again."),
                               String(localized: "Saving restarts nothing. The value is sent once, signed on this iPhone, and never shown again.")))
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    .onDisappear { entry.clear() }
  }

  private func save() {
    let key = secret.key, name = secret.name
    Task {
      // The value leaves the field only into the signed change; the model empties the field once it was sent. The
      // reason is what Touch ID's prompt says: the key by its name.
      if await model.setSecret(key, from: entry, reason: String(localized: "set \(name)")) != .cancelled { close() }
    }
  }
}

/// A new Slack workspace: its nickname and any of its three keys (the User OAuth Token links it; the Client ID and
/// Secret are for the sign-in alternative).
struct AddSlackSheet: View {
  let model: SecretsModel
  let close: () -> Void
  @State private var label = ""
  @State private var token = SecretEntry()
  @State private var clientId = SecretEntry()
  @State private var clientSecret = SecretEntry()

  var body: some View {
    let slack = model.overview?.slack ?? SlackInfo()
    let l = SecretsLabel.normalize(label)
    let labelOK = SecretsLabel.valid(l, pattern: slack.labelPattern) && !(slack.workspaces.contains { $0.label == l })
    let checks = [(token, "^xoxp-[A-Za-z0-9-]{20,250}$"), (clientId, "^\\d+\\.\\d+$"), (clientSecret, "^[0-9a-f]{32}$")]
      .map { SecretFormat.check($0.0.value, pattern: $0.1) }
    let fieldsOK = checks.allSatisfy { $0 == .ok || $0 == .empty } && checks.contains(.ok)
    SecretsSheet(title: String(localized: "Add a Slack Workspace"), action: String(localized: "Save"), canAct: labelOK && fieldsOK && !model.busy,
                 act: { save(l) }, close: { clearAll(); close() }) {
      TextField("Nickname (e.g. work)", text: $label).textFieldStyle(.roundedBorder).autocorrectionDisabled()
      Text(slack.labelHint.isEmpty ? String(localized: "lowercase letters, digits and _, up to 16") : slack.labelHint).font(.caption).foregroundStyle(.secondary)
      SecureField("User OAuth Token (xoxp-…)", text: $token.value).textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
      Text("Only for Connect through Slack sign-in (optional):").font(.caption).foregroundStyle(.secondary)
      SecureField("Client ID", text: $clientId.value).textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
      SecureField("Client Secret", text: $clientSecret.value).textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
      if checks.contains(.mismatch) || checks.contains(.unusable) {
        Text("A field does not look right: a User OAuth Token starts with xoxp-, a Client ID looks like 1234567890.1234567890, a Client Secret is 32 characters 0-9 a-f.")
          .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
      }
      Text(SecretsWords.pick(String(localized: "Each key is saved on its own and asks for Touch ID or your password. Saving restarts nothing."),
                             String(localized: "Each key is saved on its own and asks for \(SecretsWords.unlock). Saving restarts nothing."))).font(.caption).foregroundStyle(.secondary)
    }
    .onDisappear { clearAll() }
  }

  private func save(_ label: String) {
    let keys = SlackWorkspace.keys(label)
    Task {
      for (entry, key) in [(token, keys.userToken), (clientId, keys.clientId), (clientSecret, keys.clientSecret)] where !entry.value.isEmpty {
        let outcome = await model.setSecret(key, from: entry, reason: String(localized: "set \(KeyNames.name(key: key))"))
        if outcome != .done { return }
      }
      clearAll()
      close()
    }
  }

  private func clearAll() { token.clear(); clientId.clear(); clientSecret.clear() }
}

/// The payment card form, as the web panel's: card, billing address, limits and payments on, in one change.
struct CardSheet: View {
  let model: SecretsModel
  let close: () -> Void
  @State private var card = CardEntry()
  @State private var perPayment = ""
  @State private var monthly = ""
  @State private var enabled = false
  @State private var filled = false

  var body: some View {
    let pay = model.payments ?? SecretsPayments()
    let cardProblem = card.isEmpty ? nil : card.problem
    let limitsOK = [perPayment, monthly].allSatisfy { $0.isEmpty || $0.range(of: #"^[0-9]{1,6}([.,][0-9]{1,2})?$"#, options: .regularExpression) != nil }
    SecretsSheet(title: String(localized: "Card and Limits"), width: 520, action: String(localized: "Save"),
                 canAct: cardProblem == nil && limitsOK && !model.busy && (!card.isEmpty || pay.card != nil || !enabled), act: save,
                 close: { card.clear(); close() }) {
      Text("Leave the card blank to keep the saved one. The card is stored encrypted on the server and never shown again; the assistant sees only the brand and the last 4 digits.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
        GridRow {
          TextField("Card number", text: $card.number).gridCellColumns(2).codeField()
          TextField("MM/YY", text: $card.exp).frame(width: 70)
          SecureField("CVC", text: $card.cvc).frame(width: 60)
        }
        GridRow { TextField("Name on card", text: $card.name).gridCellColumns(4) }
        GridRow { TextField("Billing address", text: $card.line1).gridCellColumns(4) }
        GridRow { TextField("Address line 2 (optional)", text: $card.line2).gridCellColumns(4) }
        GridRow {
          TextField("City", text: $card.city)
          TextField("Postal code", text: $card.postal)
          TextField("Country", text: $card.country).gridCellColumns(2)
        }
      }
      .textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
      if let cardProblem { Text(cardProblem).font(.callout).foregroundStyle(.orange) }
      Divider()
      #if os(macOS)
      HStack(spacing: 8) {
        Text("Limits (\(pay.currency))")
        TextField("Per payment", text: $perPayment).frame(width: 90).multilineTextAlignment(.trailing)
        Text("per payment").foregroundStyle(.secondary)
        TextField("A month", text: $monthly).frame(width: 90).multilineTextAlignment(.trailing)
        Text("a month").foregroundStyle(.secondary)
      }
      .textFieldStyle(.roundedBorder)
      #else
      // The iPhone's width has room for one limit a line.
      Text("Limits (\(pay.currency))")
      Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
        GridRow {
          TextField("Per payment", text: $perPayment).frame(width: 110).multilineTextAlignment(.trailing).amountField()
          Text("per payment").foregroundStyle(.secondary)
        }
        GridRow {
          TextField("A month", text: $monthly).frame(width: 110).multilineTextAlignment(.trailing).amountField()
          Text("a month").foregroundStyle(.secondary)
        }
      }
      .textFieldStyle(.roundedBorder)
      #endif
      if !limitsOK { Text("Limits are amounts like 200 or 49.90; empty means no limit.").font(.callout).foregroundStyle(.orange) }
      Toggle("Payments on", isOn: $enabled)
    }
    .onAppear {
      guard !filled else { return }
      filled = true
      perPayment = pay.perPayment ?? ""; monthly = pay.monthly ?? ""; enabled = pay.enabled
    }
    .onDisappear { card.clear() }
  }

  private func save() {
    let pay = model.payments ?? SecretsPayments()
    let limitsChanged = perPayment != (pay.perPayment ?? "") || monthly != (pay.monthly ?? "")
    // The card alone: card.save; anything else of the form too: pay.save with all of it, as the web panel's form.
    let extra: [String: any Sendable] = !card.isEmpty && !limitsChanged && enabled == pay.enabled ? [:]
      : ["per_payment": perPayment, "monthly": monthly, "enabled": enabled]
    let reason = card.isEmpty ? String(localized: "change your payment settings")
               : extra.isEmpty ? String(localized: "replace your payment card") : String(localized: "replace your payment card and its limits")
    Task { if await model.saveCard(card, extra: extra, reason: reason) != .cancelled { close() } }
  }
}

/// The full diff of a code change the assistant asks to make.
struct DiffSheet: View {
  let pending: SelfAdminView.Pending
  let model: SecretsModel
  let close: () -> Void
  @State private var text: String?
  @State private var error: String?

  var body: some View {
    SecretsSheet(title: pending.summary?.title.isEmpty == false ? pending.summary!.title : pending.sentence, width: 760, close: close) {
      ScrollView([.vertical, .horizontal]) {
        if let text {
          Text(DiffSheet.colored(text))
            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let error {
          Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).padding(8)
        } else {
          ProgressView().padding(20)
        }
      }
      .frame(height: 460)
      .border(Color.separatorLine)
    }
    .task {
      do { text = try await model.backend.selfAdminDiff(id: pending.id) } catch { self.error = SecretsProblem(error).message }
    }
  }

  /// The diff as one text (selectable across lines), added lines green, removed red, hunks blue.
  static func colored(_ text: String) -> AttributedString {
    var out = AttributedString()
    for (i, line) in text.components(separatedBy: "\n").enumerated() {
      var a = AttributedString((i == 0 ? "" : "\n") + line)
      a.foregroundColor = color(line)
      out += a
    }
    return out
  }

  /// Darker in the light look, lighter in the dark one: the system green and red are too faint as text on white.
  static func color(_ line: String) -> Color {
    func tone(_ light: UInt32, _ dark: UInt32) -> Color { Color.tone(light, dark: PlatformColor.rgb(dark)) }
    if line.hasPrefix("+++") || line.hasPrefix("---") { return .secondary }
    if line.hasPrefix("+") { return tone(0x1A7F37, 0x3FB950) }
    if line.hasPrefix("-") { return tone(0xCF222E, 0xF85149) }
    if line.hasPrefix("@@") { return tone(0x0550AE, 0x79C0FF) }
    return .primary
  }
}

/// The host's screenshot of the page it is asked to pay on (the button it will press outlined in red).
struct ShotSheet: View {
  let pending: SelfAdminView.Pending
  let model: SecretsModel
  let close: () -> Void
  @State private var image: PlatformImage?
  @State private var error: String?

  var body: some View {
    SecretsSheet(title: pending.purchase?.site ?? pending.sentence, width: 760, close: close) {
      Group {
        if let image {
          Image(platformImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        } else if let error {
          Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        } else {
          ProgressView()
        }
      }
      .frame(maxWidth: .infinity).frame(height: 460)
      if let b = pending.purchase?.button, !b.isEmpty {
        Text("It will press “\(b)” (outlined in red).").font(.callout).foregroundStyle(.secondary)
      }
    }
    .task {
      do { image = PlatformImage(data: try await model.backend.selfAdminShot(id: pending.id)) } catch { self.error = SecretsProblem(error).message }
    }
  }
}
