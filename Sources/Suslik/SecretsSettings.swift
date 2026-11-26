import AppKit
import SwiftUI
import SuslikKit

// feature: settings.secrets
// feature: secrets.keys
/// Settings ▸ Secrets (owner only): what the gateway's secrets web panel shows and changes, in five pages as the web
/// panel groups them: API keys, Google accounts, Slack workspaces, the assistant's requests (self-administration) and
/// payments. Every change is signed by this Mac's key right after Touch ID or the password (MacKey); the bar at the
/// bottom says what the server answered, word for word, and follows the apply. Typed values live only in the sheet
/// that sends them and are cleared when it closes.
///
/// Built from the shared pieces below only (SecretsBadge, SecretKeyRow, SecretsSheet, SecretsStatusBar inside the
/// standard grouped Form): SecretsComponentGuardTests fails when a page draws its own.
struct SecretsSettings: View {
  @State private var model: SecretsModel
  @State private var page: SecretsPage = .keys
  @State private var sheet: SecretsSheetKind?
  @State private var confirm: SecretsConfirm?

  init(backend: Backend, signer: SecretsSigner = MacKeySigner()) {
    _model = State(initialValue: SecretsModel(backend: backend, signer: signer))
  }

  /// For pictures and tests: a model already loaded, on [page].
  init(model: SecretsModel, page: SecretsPage) {
    _model = State(initialValue: model)
    _page = State(initialValue: page)
  }

  @Bindable private var router = SettingsRouter.shared

  var body: some View {
    let pages = SecretsPage.shown(model.overview)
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
          switch pages.contains(page) ? page : .keys {
          case .keys: SecretsKeysPage(model: model, sheet: $sheet, confirm: $confirm)
          case .google: SecretsGooglePage(model: model, sheet: $sheet, confirm: $confirm)
          case .slack: SecretsSlackPage(model: model, sheet: $sheet, confirm: $confirm)
          case .approvals: SecretsApprovalsPage(model: model, sheet: $sheet, confirm: $confirm)
          case .payments: SecretsPaymentsPage(model: model, sheet: $sheet, confirm: $confirm)
          }
        } else {
          SecretsLoadRow(problem: model.loadProblem) { Task { await model.load() } }
        }
      }
      .formStyle(.grouped)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if let s = model.status { SecretsStatusBar(status: s, overview: model.overview) { model.dismissStatus() } }
    }
    .task { await model.load() }
    // Back from Google's or Slack's sign-in in the browser: read what the host did.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await model.load() } }
    .onDisappear { model.stop() }
    .onChange(of: model.wantsEnrollment) { _, want in
      if want { model.wantsEnrollment = false; sheet = .setUp }
    }
    // feature: connect.list
    // A connection that needs a key opens it here (SettingsRouter.openSecret): its page, its Set sheet.
    .onChange(of: model.overview) { _, _ in openRequestedKey() }
    .onChange(of: router.secretKey) { _, _ in openRequestedKey() }
    .onAppear { openRequestedKey() }
    .sheet(item: $sheet) { kind in SecretsSheetContent(kind: kind, model: model) { sheet = nil } }
    .confirmationDialog(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { c in
      Button(c.button, role: c.destructive ? .destructive : nil) { c.action() }
    } message: { c in
      if let m = c.message { Text(m) }
    }
  }
}

extension SecretsSettings {
  /// Opens the key a connection asked for, once the keys are read: on the API Keys page, its Set sheet (when this
  /// server lists it; otherwise the page alone).
  private func openRequestedKey() {
    guard let k = router.secretKey, let o = model.overview, sheet == nil else { return }
    router.secretKey = nil
    page = .keys
    if let s = o.key(k), s.kind == "secret" { sheet = .setKey(s) }
  }
}

enum SecretsPage: String, CaseIterable, Identifiable {
  case keys, google, slack, approvals, payments
  var id: String { rawValue }

  /// The server's name for the page in the overview's `only`.
  var published: String { self == .approvals ? "selfadmin" : rawValue }

  /// The pages the server publishes (all of them unless its overview says `only`); API Keys always.
  static func shown(_ o: SecretsOverview?) -> [SecretsPage] {
    allCases.filter { $0 == .keys || o?.publishes($0.published) != false }
  }

  @MainActor func title(_ model: SecretsModel) -> String {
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
    case .addSlack: "slack"
    case .card: "card"
    case .diff(let p): "diff:" + p.id
    case .shot(let p): "shot:" + p.id
    }
  }
}

// MARK: - Shared pieces

/// The one status mark of the Secrets pane: a symbol in the state's colour and a word ("Set", "Not set", "Linked",
/// "Required", "HIGH risk", a history import's "Importing"), as System Settings marks a state.
struct SecretsBadge: View {
  /// busy: under way (a history import), in the accent colour.
  enum Tone { case good, off, warn, bad, busy }
  let text: String
  let tone: Tone
  /// The name its words are measured by in `--captures` (TextContrast), when they are.
  var probe: String?

  var body: some View {
    Label {
      Text(text).foregroundStyle(tone == .bad ? SecretsBadge.badText : tone == .warn ? SecretsBadge.warnText : SecretsBadge.quietText)
        .contrastProbe(probe)
    } icon: {
      Image(systemName: symbol).foregroundStyle(color)
    }
    .font(.callout).labelStyle(.titleAndIcon).lineLimit(1).fixedSize()
  }

  /// The words in orange and red, darker in the light look: the system orange on a light form was 2.3:1, under WCAG's
  /// 4.5:1 (measured in `--captures connections`). In the dark look the system orange reads at 5.9:1 and stays; the
  /// system red read 4.4:1 on a sheet (Telegram's reason for a failed sign-in), so it is a lighter red there.
  static let warnText = tone(0xA85000, dark: .systemOrange)
  static let badText = tone(0xC4211A, dark: NSColor(srgbRed: 1, green: 0.42, blue: 0.4, alpha: 1))
  /// Second-rank words (what a row does, a hint, a footer): the system's secondary grey read 3.9:1 on a light form and
  /// sheet, under WCAG's 4.5:1 (measured in `--captures connections`); this one reads about 5:1, the dark look's as it was.
  static let quietText = tone(0x636363, dark: .secondaryLabelColor)

  private static func tone(_ light: UInt32, dark: NSColor) -> Color {
    let l = NSColor(srgbRed: CGFloat(light >> 16 & 0xFF) / 255, green: CGFloat(light >> 8 & 0xFF) / 255, blue: CGFloat(light & 0xFF) / 255, alpha: 1)
    return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : l })
  }

  private var symbol: String {
    switch tone {
    case .good: "checkmark.circle.fill"
    case .off: "circle.dashed"
    case .warn: "exclamationmark.circle.fill"
    case .bad: "exclamationmark.triangle.fill"
    case .busy: "arrow.down.circle.fill"
    }
  }

  private var color: Color {
    switch tone {
    case .good: .green
    case .off: .secondary
    case .warn: .orange
    case .bad: .red
    case .busy: .accentColor
    }
  }
}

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
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        // What it is called, never its variable name.
        Text(title ?? secret.name).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        SecretsBadge(text: secret.set ? String(localized: "Set") : String(localized: "Not set"), tone: secret.set ? .good : .off)
        if secret.required && !secret.set { SecretsBadge(text: String(localized: "Required"), tone: .bad) }
        Spacer(minLength: 8)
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
      let when = Date(timeIntervalSince1970: at).formatted(date: .abbreviated, time: .shortened)
      parts.append(s.changedBy.map { String(localized: "changed \(when) from \($0)") } ?? String(localized: "changed \(when)"))
    }
    if !s.restartsAssistant { parts.append(String(localized: "saving restarts nothing")) }
    return parts.joined(separator: " · ")
  }
}

/// The one sheet layout of the pane: a title, what it is about, its fields, and Cancel + the action.
struct SecretsSheet<Content: View>: View {
  let title: String
  var monospacedTitle = false
  var width: CGFloat = 460
  /// nil: a sheet that only shows something (Done).
  var action: String?
  var canAct = true
  var act: () -> Void = {}
  /// What the closing button says: in a sheet without an action "Done" unless given ("Cancel" while a sign-in runs);
  /// next to an action "Cancel" unless given ("Close" next to Start Again, once a sign-in failed).
  var closeTitle: String?
  let close: () -> Void
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(monospacedTitle ? .headline.monospaced() : .headline).lineLimit(2)
      content
      HStack {
        Spacer()
        if let action {
          Button(closeTitle ?? String(localized: "Cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
          Button(action, action: act).keyboardShortcut(.defaultAction).disabled(!canAct)
        } else if let closeTitle {
          Button(closeTitle, role: .cancel, action: close).keyboardShortcut(.cancelAction)
        } else {
          Button("Done", action: close).keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(20)
    .frame(width: width)
  }
}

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
    SecretsSheet(title: String(localized: "Set Up This Mac"), action: String(localized: "Set Up"), canAct: digits.count == 6 && !model.busy, act: {
      let c = digits
      code = ""
      Task {
        let name = "Mac · " + (Host.current().localizedName ?? DiagnosticsReporter.macModel)
        if await model.enroll(code: c, name: name, reason: String(localized: "set up this Mac for changes to your secrets")) != .cancelled { close() }
      }
    }, close: { code = ""; close() }) {
      Text("Type the 6-digit code from your authenticator app (the same one the web panel asks for). This Mac then makes its own key in its Secure Enclave; after that every change asks for Touch ID or your password, and your server checks it.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      TextField("Authenticator code", text: $code).textFieldStyle(.roundedBorder).font(.title3.monospacedDigit())
        .textContentType(.oneTimeCode).autocorrectionDisabled()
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
    let verdict = SecretFormat.check(entry.value, pattern: secret.pattern)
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
      Text(secret.restartsAssistant ? "Saving restarts the assistant (about a minute). The value is sent once, signed on this Mac, and never shown again."
                                    : "Saving restarts nothing. The value is sent once, signed on this Mac, and never shown again.")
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
      Text("Each key is saved on its own and asks for Touch ID or your password. Saving restarts nothing.").font(.caption).foregroundStyle(.secondary)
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
          TextField("Card number", text: $card.number).gridCellColumns(2)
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
      HStack(spacing: 8) {
        Text("Limits (\(pay.currency))")
        TextField("Per payment", text: $perPayment).frame(width: 90).multilineTextAlignment(.trailing)
        Text("per payment").foregroundStyle(.secondary)
        TextField("A month", text: $monthly).frame(width: 90).multilineTextAlignment(.trailing)
        Text("a month").foregroundStyle(.secondary)
      }
      .textFieldStyle(.roundedBorder)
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
      .border(Color(nsColor: .separatorColor))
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
    func tone(_ light: UInt32, _ dark: UInt32) -> Color {
      func c(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1) }
      return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? c(dark) : c(light) })
    }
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
  @State private var image: NSImage?
  @State private var error: String?

  var body: some View {
    SecretsSheet(title: pending.purchase?.site ?? pending.sentence, width: 760, close: close) {
      Group {
        if let image {
          Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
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
      do { image = NSImage(data: try await model.backend.selfAdminShot(id: pending.id)) } catch { self.error = SecretsProblem(error).message }
    }
  }
}
