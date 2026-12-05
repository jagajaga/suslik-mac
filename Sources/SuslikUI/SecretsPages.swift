import SwiftUI
import SuslikKit

private func when(_ t: TimeInterval?) -> String {
  guard let t else { return "" }
  return When.dateTime(Date(timeIntervalSince1970: t))
}

private func day(_ t: TimeInterval?) -> String {
  guard let t else { return "" }
  return When.date(Date(timeIntervalSince1970: t))
}

/// Asks before a key is cleared.
@MainActor private func clearing(_ s: SecretKey, _ model: SecretsModel, _ confirm: Binding<SecretsConfirm?>) {
  confirm.wrappedValue = SecretsConfirm(
    title: String(localized: "Clear \(s.name)?"),
    message: s.restartsAssistant ? String(localized: "The value is removed from the server and the assistant restarts (about a minute).")
                                 : String(localized: "The value is removed from the server."),
    button: String(localized: "Clear")) {
      Task { await model.send(SecretChange("secret.clear", ["key": s.key], reason: String(localized: "clear \(s.name)"))) }
    }
}

// MARK: - API keys

// feature: secrets.keys
// feature: secrets.step_up
/// This Mac's set-up, the server's keys (required first, then the rest, as the web lists them), the last apply and the
/// device keys that may make changes.
extension SecretsKeysPage {
  /// The keys under Required and under Optional: exactly as the server marks them (`required`, from its AI provider and
  /// the modules switched on); the app decides nothing about it.
  static func groups(_ keys: [SecretKey]) -> [(String, [SecretKey])] {
    [(String(localized: "Required"), keys.filter(\.required)), (String(localized: "Optional"), keys.filter { !$0.required })]
  }
}

struct SecretsKeysPage: View {
  let model: SecretsModel
  @Binding var sheet: SecretsSheetKind?
  @Binding var confirm: SecretsConfirm?

  var body: some View {
    let o = model.overview!
    // The Google client and Slack keys are on their own pages, with their accounts; the Google client's here when the
    // server has no Google page (a server set up from the setup page: Settings ▸ Connections signs the account in).
    let keys = o.publishes("google") ? o.apiKeys.filter { !$0.key.hasPrefix("GOOGLE_OAUTH_") } : o.apiKeys
    Section {
      SecretsActionRow {
        if model.enrolled {
          SecretsBadge(text: SecretsWords.pick(String(localized: "This Mac can make changes"), String(localized: "This iPhone can make changes")), tone: .good)
        } else {
          SecretsBadge(text: SecretsWords.pick(String(localized: "This Mac is not set up for changes"), String(localized: "This iPhone is not set up for changes")), tone: .off)
        }
      } actions: {
        if !model.enrolled { Button(SecretsWords.pick(String(localized: "Set Up This Mac…"), String(localized: "Set Up This iPhone…"))) { sheet = .setUp } }
      }
    } header: {
      Text(SecretsWords.pick(String(localized: "This Mac"), String(localized: "This iPhone")))
    } footer: {
      Text(model.enrolled
           ? SecretsWords.pick(String(localized: "Every change asks for Touch ID or your password, and your server checks that it was signed on this Mac."),
                               String(localized: "Every change asks for \(SecretsWords.unlock), and your server checks that it was signed on this iPhone."))
           : SecretsWords.pick(String(localized: "Once, with the 6-digit code of your authenticator app. After that every change asks for Touch ID or your password."),
                               String(localized: "Once, with the 6-digit code of your authenticator app. After that every change asks for \(SecretsWords.unlock).")))
        .font(.caption).quietWords()
    }
    let groups = SecretsKeysPage.groups(keys)
    ForEach(groups.filter { !$0.1.isEmpty }, id: \.0) { title, list in
      Section {
        ForEach(list) { s in
          SecretKeyRow(secret: s, change: { sheet = .setKey(s) }, clear: { clearing(s, model, $confirm) })
        }
      } header: {
        Text(title)
      } footer: {
        if title == groups.last?.0 || groups.last?.1.isEmpty == true {
          Text("Values are write-only: the server never shows a stored secret, only whether it is set and its last 4 characters. Saving a key restarts the assistant (about a minute) unless it says it restarts nothing.")
            .font(.caption).quietWords()
        }
      }
    }
    if let a = o.apply {
      Section("Last Change on the Server") {
        LabeledContent {
          Text(when(a.at)).foregroundStyle(.secondary)
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            SecretsBadge(text: SecretsStatusBar.applyLine(a, o), tone: a.failed ? .bad : a.state == "applied" ? .good : .warn)
            if let src = a.source { Text(SecretsKeysPage.source(src)).font(.caption).quietWords() }
          }
        }
      }
    }
    Section {
      if o.devices.isEmpty { Text("No device is set up for changes yet.").foregroundStyle(.secondary) }
      ForEach(o.devices) { d in
        SecretsActionRow {
          VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
              Text(d.name.isEmpty ? d.id : d.name)
              if d.id == model.thisKeyId { SecretsBadge(text: SecretsWords.pick(String(localized: "This Mac"), String(localized: "This iPhone")), tone: .good) }
            }
            Text(d.enrolled.map { String(localized: "key \(d.id) · set up \(day($0))") } ?? String(localized: "key \(d.id)"))
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        } actions: {
          Button("Forget…") {
            confirm = SecretsConfirm(
              title: String(localized: "Forget “\(d.name)”?"),
              message: String(localized: "That device can no longer change your secrets until it is set up again with your authenticator code."),
              button: String(localized: "Forget")) {
                Task { await model.send(SecretChange("device.forget", ["device": d.id], reason: String(localized: "forget the device key “\(d.name)”"))) }
              }
          }
        }
      }
    } header: {
      Text("Devices That Can Make Changes")
    }
  }
}

extension SecretsKeysPage {
  /// Where the last change came from: app | web | app+web | host.
  static func source(_ s: String) -> String {
    switch s {
    case "app": String(localized: "made in an app")
    case "web": String(localized: "made on the web panel")
    case "app+web": String(localized: "made in an app and on the web panel")
    case "host": String(localized: "made on the server")
    default: s
    }
  }
}

// MARK: - Google

// feature: secrets.google
/// The Google accounts, connecting one more (in the browser), re-login and unlink, and the OAuth client's two keys.
struct SecretsGooglePage: View {
  let model: SecretsModel
  @Binding var sheet: SecretsSheetKind?
  @Binding var confirm: SecretsConfirm?
  @State private var label = ""

  var body: some View {
    let o = model.overview!, g = o.google
    Section {
      if g.accounts.isEmpty { Text("No Google accounts linked yet.").foregroundStyle(.secondary) }
      ForEach(g.accounts) { a in
        VStack(alignment: .leading, spacing: 3) {
          SecretsActionRow(alignment: .firstTextBaseline, spacing: 8, minLength: 8) {
            Text(a.email.isEmpty ? a.label : a.email).lineLimit(1).truncationMode(.middle)
            SecretsBadge(text: a.linked ? String(localized: "Linked") : String(localized: "Token missing"), tone: a.linked ? .good : .bad)
          } actions: {
            if let u = a.reloginUrl {
              Button("Re-login…") { Platform.open(u) }
                .help(String(localized: "Sign in with Google again in your browser for a fresh token (fixes an expired one; tokens of a Google app in testing expire every 7 days)."))
            }
            Button("Unlink…") {
              confirm = SecretsConfirm(
                title: String(localized: "Unlink \(a.email.isEmpty ? a.label : a.email)?"),
                message: String(localized: "The token is revoked at Google and the account is removed; the assistant can no longer read its mail, calendar or files."),
                button: String(localized: "Unlink")) {
                  Task { await model.send(SecretChange("google.unlink", ["label": a.label], reason: String(localized: "unlink the Google account \(a.label)"))) }
                }
            }
          }
          Text(a.linkedAt.map { String(localized: "label \(a.label) · linked \(day($0))") } ?? String(localized: "label \(a.label)"))
            .font(.caption).quietWords()
        }
        .padding(.vertical, 2)
      }
    } header: {
      Text("Google Accounts")
    } footer: {
      Text("Access: \(g.scopes.joined(separator: " · ")), read and write. Re-login refreshes an expired token under the same label.")
        .font(.caption).quietWords()
    }
    Section {
      if g.configured {
        let l = SecretsLabel.normalize(label)
        let connect = Button("Connect in Browser…") { if let u = g.connectURL(label: l) { Platform.open(u); label = "" } }
          .disabled(g.connectURL(label: l) == nil || g.accounts.contains { $0.label == l })
        #if os(macOS)
        LabeledContent("Nickname") {
          HStack {
            TextField("Nickname", text: $label, prompt: Text("personal, work…")).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
              .autocorrectionDisabled().frame(width: 160)
            connect
          }
        }
        #else
        // The iPhone: the field across the row, the button under it.
        TextField("Nickname", text: $label, prompt: Text("Nickname: personal, work…")).plainField()
        connect
        #endif
        Text(label.isEmpty || SecretsLabel.valid(l, pattern: g.labelPattern) ? "Give the account a short nickname, not the email: you pick the account on Google's page, and the email is found by itself."
                                                                               : "Use a-z, 0-9 and _ (up to 16), starting with a letter.")
          .font(.caption).foregroundStyle(label.isEmpty || SecretsLabel.valid(l, pattern: g.labelPattern) ? Color.secondary : Color.orange)
      } else {
        Text("To link accounts, set \((g.needs.isEmpty ? ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"] : g.needs).map { o.name(of: $0) }.joined(separator: ", ")) below first.")
          .foregroundStyle(.secondary)
      }
      if let r = g.lastResult {
        LabeledContent {
          Text(when(r.at)).foregroundStyle(.secondary)
        } label: {
          Text("Last sign-in: \(r.message)").foregroundStyle(r.ok ? Color.secondary : Color.red).textSelection(.enabled)
        }
      }
    } header: {
      Text("Connect a Google Account")
    } footer: {
      Text("Sign-in happens in your browser. Come back here afterwards: the list updates when Suslik is in front again.")
        .font(.caption).quietWords()
    }
    let client = o.secrets.filter { $0.key.hasPrefix("GOOGLE_OAUTH_") } + o.strayGoogleTokens
    if !client.isEmpty {
      Section("OAuth Client") {
        ForEach(client) { s in SecretKeyRow(secret: s, change: { sheet = .setKey(s) }, clear: { clearing(s, model, $confirm) }) }
      }
    }
  }
}

// MARK: - Slack

// feature: secrets.slack
/// Each Slack workspace with its state and last result, linking by pasting the User OAuth Token or through Slack's
/// sign-in, unlinking, adding one, and how to make the Slack app.
struct SecretsSlackPage: View {
  let model: SecretsModel
  @Binding var sheet: SecretsSheetKind?
  @Binding var confirm: SecretsConfirm?

  var body: some View {
    let o = model.overview!, s = o.slack
    if s.workspaces.isEmpty {
      Section("Slack Workspaces") { Text("No Slack workspace yet.").foregroundStyle(.secondary) }
    }
    ForEach(s.workspaces) { w in
      Section {
        VStack(alignment: .leading, spacing: 3) {
          SecretsActionRow(alignment: .firstTextBaseline, spacing: 8, minLength: 8) {
            SecretsBadge(text: w.linked ? String(localized: "Linked") : String(localized: "Not linked"), tone: w.linked ? .good : .off)
          } actions: {
            if let u = w.connectUrl { Button(w.linked ? "Re-link in Browser…" : "Connect in Browser…") { Platform.open(u) } }
            if w.linked {
              Button("Unlink…") {
                confirm = SecretsConfirm(
                  title: String(localized: "Unlink the Slack workspace “\(w.label)”?"),
                  message: String(localized: "Its token is dropped; the assistant can no longer search or write in it."),
                  button: String(localized: "Unlink")) {
                    Task { await model.send(SecretChange("slack.unlink", ["label": w.label], reason: String(localized: "unlink the Slack workspace \(w.label)"))) }
                  }
              }
            }
          }
          Text(SecretsSlackPage.info(w)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if let r = w.lastResult {
            Text("Last try \(when(r.at)): \(r.message)").font(.callout).foregroundStyle(r.ok ? Color.secondary : Color.red)
              .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          }
        }
        .padding(.vertical, 2)
        // A key the server has not listed yet: its wire kind (SecretKey.kind).
        ForEach([(w.userTokenKey, "slack_user_token", String(localized: "User OAuth Token")),
                 (w.clientIdKey, "slack_client_id", String(localized: "Client ID (sign-in only)")),
                 (w.clientSecretKey, "slack_client_secret", String(localized: "Client Secret (sign-in only)"))], id: \.0) { key, kind, title in
          let k = o.key(key) ?? SecretKey(key: key, kind: kind, restartsAssistant: false)
          SecretKeyRow(secret: k, title: title, change: { sheet = .setKey(k) }, clear: { clearing(k, model, $confirm) })
        }
      } header: {
        Text("Slack «\(w.label)»")
      }
    }
    Section {
      Button("Add a Workspace…") { sheet = .addSlack }
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(s.steps.enumerated()), id: \.offset) { i, step in
          Text("\(i + 1). \(step)").fixedSize(horizontal: false, vertical: true)
        }
      }
      .font(.callout)
      if !s.notNeeded.isEmpty { Text(s.notNeeded).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
      if let u = s.createAppUrl { Link("Create the Slack App in Your Browser", destination: u) }
    } header: {
      Text("Link a Workspace")
    } footer: {
      Text("Pasting a token restarts nothing: the server checks it with Slack and shows the result here.").font(.caption).quietWords()
    }
  }

  /// "Org A / octocat · linked 18 Nov 2026 · 31 scopes · write: yes", or what to do to link it.
  static func info(_ w: SlackWorkspace) -> String {
    guard w.linked else { return String(localized: "Not linked yet: paste its User OAuth Token below.") }
    var parts = ["\(w.team) / \(w.user)"]
    if let at = w.linkedAt { parts.append(String(localized: "linked \(day(at))")) }
    parts.append(String(localized: "\(w.scopes) scopes"))
    parts.append(w.canWrite ? String(localized: "write: yes") : String(localized: "write: no"))
    return parts.joined(separator: " · ")
  }
}

// MARK: - Self-administration

// feature: secrets.selfadmin
/// What the assistant asks to change about itself: each waiting request with exactly what it does, its reason, the
/// code change's summary and full diff or the payment's page and screenshot; approve once, always, or deny; lock and
/// unlock; the standing permissions; recent history.
struct SecretsApprovalsPage: View {
  let model: SecretsModel
  @Binding var sheet: SecretsSheetKind?
  @Binding var confirm: SecretsConfirm?

  var body: some View {
    if let sa = model.selfAdmin, sa.published {
      Section {
        SecretsActionRow(spacing: 10) {
          SecretsBadge(text: sa.enabled ? String(localized: "On") : String(localized: "Off: the server ignores every request and decision"), tone: sa.enabled ? .good : .off)
          if sa.locked { SecretsBadge(text: String(localized: "Locked"), tone: .warn) }
        } actions: {
          if sa.locked {
            Button("Unlock…") { Task { await model.send(SecretChange("selfadmin.unlock", reason: String(localized: "unlock self-administration"))) } }
          } else {
            Button("Lock Now") { Task { await model.send(SecretChange("selfadmin.lock", reason: "")) } }
              .help(String(localized: "Refuses every request until you unlock."))
          }
        }
      } header: {
        Text("Self-Administration")
      } footer: {
        Text("What your assistant asks to change about itself. Nothing here runs without you.").font(.caption).quietWords()
      }
      if sa.pending.isEmpty {
        Section { Text("Nothing is waiting for you.").foregroundStyle(.secondary) }
      }
      ForEach(sa.pending) { p in PendingSection(p: p, model: model, sheet: $sheet, confirm: $confirm) }
      Section("Always Allowed") {
        if sa.grants.isEmpty { Text("Nothing is always allowed: every change asks you.").foregroundStyle(.secondary) }
        ForEach(sa.grants) { g in
          SecretsActionRow {
            VStack(alignment: .leading, spacing: 1) {
              Text(SecretsApprovalsPage.grant(g.kind))
              Text(g.created.map { String(localized: "used \(g.uses)× · since \(day($0))") } ?? String(localized: "used \(g.uses)×"))
                .font(.caption).quietWords()
            }
          } actions: {
            Button("Revoke…") {
              confirm = SecretsConfirm(title: String(localized: "Stop Always Allowing “\(SecretsApprovalsPage.grant(g.kind))”?"),
                                       message: String(localized: "The assistant asks you again for this kind of change."),
                                       button: String(localized: "Revoke")) {
                Task { await model.send(SecretChange("grant.revoke", ["grant": g.id], reason: String(localized: "revoke the permission \(g.kind)"))) }
              }
            }
          }
        }
      }
      if !sa.history.isEmpty {
        Section("Recent History") {
          ForEach(Array(sa.history.prefix(30).enumerated()), id: \.offset) { _, line in
            Text(line).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      Section {
        Text(SecretsWords.pick(String(localized: "Approving asks for Touch ID or your password, and your server checks the signature. Never give your authenticator code to the assistant."),
                               String(localized: "Approving asks for \(SecretsWords.unlock), and your server checks the signature. Never give your authenticator code to the assistant.")))
          .font(.caption).quietWords()
      }
    } else if model.selfAdmin != nil {
      Section("Self-Administration") { Text("Self-administration has not published anything yet.").foregroundStyle(.secondary) }
    } else {
      Section { SecretsLoadRow(problem: nil) {} }
    }
  }
}

/// One waiting request.
private struct PendingSection: View {
  let p: SelfAdminView.Pending
  let model: SecretsModel
  @Binding var sheet: SecretsSheetKind?
  @Binding var confirm: SecretsConfirm?

  var body: some View {
    let args: [String: any Sendable] = ["id": p.id, "digest": p.digest]
    Section {
      SecretsBadge(text: p.high ? String(localized: "HIGH risk: read it twice") : String(localized: "low risk"), tone: p.high ? .bad : .good)
      LabeledContent("Exactly") {
        Text("\(p.verb) \(p.args)").font(.callout.monospaced()).textSelection(.enabled).multilineTextAlignment(.trailing)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !p.reason.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          Text("Why, in the assistant's own words (not checked):").font(.caption).quietWords()
          Text("“\(p.reason)”").fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
      }
      if let s = p.summary {
        VStack(alignment: .leading, spacing: 3) {
          Text([s.title, s.diffstat, s.tests, s.commit].filter { !$0.isEmpty }.joined(separator: " · ")).fixedSize(horizontal: false, vertical: true)
          ForEach(s.files, id: \.path) { f in
            Text("\(f.path)\(f.note.isEmpty ? "" : " — " + f.note)").font(.callout.monospaced()).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          ForEach(s.risk, id: \.self) { r in SecretsBadge(text: r, tone: .warn) }
        }
      }
      if p.hasDiff {
        SecretsActionRow {
          Text("Read the full diff before you approve.").foregroundStyle(.secondary)
        } actions: {
          Button("Show Diff…") { sheet = .diff(p) }
        }
      }
      if let b = p.purchase {
        LabeledContent("Site", value: b.url.isEmpty ? b.site : b.url)
        if !b.button.isEmpty { LabeledContent("It will press", value: "“\(b.button)”") }
        LabeledContent("Amount printed on the page") {
          SecretsBadge(text: b.amountSeen ? String(localized: "yes") : String(localized: "NO: compare with the screenshot"), tone: b.amountSeen ? .good : .bad)
        }
        if !b.amounts.isEmpty { LabeledContent("Amounts", value: b.amounts.joined(separator: ", ")) }
        SecretsActionRow {
          Text("Every payment asks for your confirmation; there is no “always”.").font(.callout).foregroundStyle(.secondary)
        } actions: {
          if b.hasShot { Button("Show Screenshot…") { sheet = .shot(p) } }
        }
      }
      if let e = p.error { Text("Last attempt: \(e)").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
      SecretsActionRow {
        Text(SecretsApprovalsPage.expiry(p)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      } actions: {
        Button("Deny") { Task { await model.send(SecretChange("approval.deny", args, reason: "")) } }
        if p.canAlways {
          Button("Always Allow This Kind…") {
            confirm = SecretsConfirm(title: String(localized: "Always allow “\(p.verb)”?"),
                                     message: String(localized: "This request runs now, and the assistant will not ask you again for this kind of change. You can revoke it below."),
                                     button: String(localized: "Always Allow"), destructive: false) {
              Task { await model.send(SecretChange("approval.always", args, reason: String(localized: "always allow: \(p.sentence)"))) }
            }
          }
        }
        Button("Approve Once") { Task { await model.send(SecretChange("approval.approve", args, reason: String(localized: "approve: \(p.sentence)"))) } }
          .buttonStyle(.borderedProminent)
      }
    } header: {
      Text("The assistant asks to \(p.sentence)").textCase(nil)
    }
  }
}

extension SecretsApprovalsPage {
  /// "Expires in 47 min"; "Waits for you" when it has no end (its id is the server's, not his).
  static func expiry(_ p: SelfAdminView.Pending) -> String {
    guard let e = p.expires else { return String(localized: "Waits for you") }
    let min = max(0, Int((e - Date().timeIntervalSince1970) / 60))
    return min >= 60 ? String(localized: "Expires in \(min / 60) h") : String(localized: "Expires in \(min) min")
  }

  /// What an "always allow" covers, in words: "Restart graph tools", never "module.restart:graph-tools".
  static func grant(_ kind: String) -> String {
    let parts = kind.split(separator: ":", maxSplits: 1).map(String.init)
    let verb = parts.first ?? kind
    let thing = parts.count > 1 ? parts[1].replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ") : ""
    return switch verb {
    case "job.run": String(localized: "Run “\(thing)” now")
    case "restart", "service.restart", "module.restart": String(localized: "Restart \(thing)")
    case "module.recreate": String(localized: "Rebuild \(thing)")
    case "module.set", "module.switch": String(localized: "Turn \(thing) on or off")
    case "skill.set": String(localized: "Turn the skill “\(thing)” on or off")
    case "setting.set": String(localized: "Change the setting “\(thing)”")
    case "login": String(localized: "Log in to \(parts.count > 1 ? parts[1] : thing)")
    default: thing.isEmpty ? String(localized: "One kind of change") : String(localized: "Changes to \(thing)")
    }
  }
}

// MARK: - Payments

// feature: secrets.payments
/// Payments on or off, the card (brand and last 4 only), the limits and this month's spending, and the attempts.
struct SecretsPaymentsPage: View {
  let model: SecretsModel
  @Binding var sheet: SecretsSheetKind?
  @Binding var confirm: SecretsConfirm?
  @State private var perPayment = ""
  @State private var monthly = ""
  @State private var filledFrom: SecretsPayments?

  var body: some View {
    if let pay = model.payments {
      if !pay.published {
        Section("Payments") { Text("Payments have not been set up on the server.").foregroundStyle(.secondary) }
      } else {
        content(pay)
      }
    } else {
      Section { SecretsLoadRow(problem: nil) {} }
    }
  }

  @ViewBuilder private func content(_ pay: SecretsPayments) -> some View {
    Section {
      Toggle(isOn: Binding(get: { pay.enabled }, set: { on in
        Task { await model.send(SecretChange(on ? "pay.on" : "pay.off", reason: String(localized: "turn payments on"))) }
      })) {
        VStack(alignment: .leading, spacing: 2) {
          Text(pay.enabled ? "Payments are on" : "Payments are off")
          Text(pay.enabled ? String(localized: "Turning them off needs no confirmation. The assistant cannot pay until you switch them on again.")
                           : SecretsWords.pick(String(localized: "The assistant cannot pay. Switching them on asks for Touch ID or your password."),
                                               String(localized: "The assistant cannot pay. Switching them on asks for \(SecretsWords.unlock).")))
            .font(.caption).quietWords().fixedSize(horizontal: false, vertical: true)
        }
      }
      .disabled(!pay.enabled && pay.card == nil)
    } header: {
      Text("Payments")
    } footer: {
      Text("The assistant pays only after you approve a summary in your own words in your chat with it. It sees the brand and the last 4 digits, never the number or the CVC.")
        .font(.caption).quietWords()
    }
    Section("Card") {
      SecretsActionRow {
        if let c = pay.card {
          VStack(alignment: .leading, spacing: 2) {
            Text("\(c.brand) •••• \(c.last4)").monospacedDigit()
            Text(SecretsPaymentsPage.cardLine(c)).font(.caption).quietWords()
          }
        } else {
          Text("No card saved.").foregroundStyle(.secondary)
        }
      } actions: {
        Button(pay.card == nil ? "Add Card…" : "Replace Card…") { sheet = .card }
        if pay.card != nil {
          Button("Delete…") {
            confirm = SecretsConfirm(title: String(localized: "Delete the payment card?"), message: String(localized: "Payments turn off until you add a card again."),
                                     button: String(localized: "Delete Card")) {
              Task { await model.send(SecretChange("card.delete", reason: String(localized: "delete your payment card"))) }
            }
          }
        }
      }
    }
    Section {
      LabeledContent("Per payment") {
        HStack(spacing: 6) {
          TextField("Per payment", text: $perPayment, prompt: Text("no limit")).labelsHidden().frame(width: 90).multilineTextAlignment(.trailing).amountField()
          Text(pay.currency).foregroundStyle(.secondary)
        }
      }
      LabeledContent("Per month") {
        HStack(spacing: 6) {
          TextField("Per month", text: $monthly, prompt: Text("no limit")).labelsHidden().frame(width: 90).multilineTextAlignment(.trailing).amountField()
          Text(pay.currency).foregroundStyle(.secondary)
        }
      }
      let valid = [perPayment, monthly].allSatisfy { $0.isEmpty || $0.range(of: #"^[0-9]{1,6}([.,][0-9]{1,2})?$"#, options: .regularExpression) != nil }
      SecretsActionRow {
        Text(SecretsPaymentsPage.month(pay)).foregroundStyle(.secondary)
      } actions: {
        Button("Save Limits") {
          Task { await model.send(SecretChange("pay.limits", ["per_payment": perPayment, "monthly": monthly],
                                               reason: String(localized: "change the payment limits"))) }
        }
        .disabled(!valid || (perPayment == (pay.perPayment ?? "") && monthly == (pay.monthly ?? "")))
      }
      if !valid { Text("Limits are amounts like 200 or 49.90; empty means no limit.").font(.callout).foregroundStyle(.orange) }
      if let r = pay.lastChange {
        Text("\(when(r.at)): \(r.message)").font(.callout).foregroundStyle(r.ok ? Color.secondary : Color.red).textSelection(.enabled)
      }
    } header: {
      Text("Limits")
    }
    .onAppear { fill(pay) }
    .onChange(of: pay) { _, p in fill(p) }
    Section("Payment Attempts") {
      if pay.attempts.isEmpty { Text("No payments yet.").foregroundStyle(.secondary) }
      ForEach(Array(pay.attempts.prefix(20).enumerated()), id: \.offset) { _, a in
        HStack(alignment: .firstTextBaseline) {
          VStack(alignment: .leading, spacing: 1) {
            Text([when(a.at), a.ref, "\(a.amount) \(a.currency)"].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " · "))
              .monospacedDigit()
            Text([a.site, a.whyText.isEmpty ? a.why : a.whyText].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).quietWords()
          }
          Spacer()
          SecretsBadge(text: a.result, tone: a.result == "paid" ? .good : a.result == "refused" || a.result == "failed" ? .bad : .off)
        }
      }
    }
  }

  private func fill(_ p: SecretsPayments) {
    guard filledFrom != p else { return }
    filledFrom = p
    perPayment = p.perPayment ?? ""
    monthly = p.monthly ?? ""
  }

  /// "expires 12/30 · name ✓ · billing address ✓ · saved 19 Oct 2026"
  static func cardLine(_ c: SecretsPayments.Card) -> String {
    var parts = [String(localized: "expires \(c.exp)"), String(localized: "name \(c.hasName ? "✓" : "—")"),
                 String(localized: "billing address \(c.hasAddress ? "✓" : "—")")]
    if let at = c.updatedAt { parts.append(String(localized: "saved \(day(at))")) }
    return parts.joined(separator: " · ")
  }

  /// "This month: 60.00 of 400.00 EUR"
  static func month(_ p: SecretsPayments) -> String {
    p.monthly.map { String(localized: "This month: \(p.spent) of \($0) \(p.currency)") } ?? String(localized: "This month: \(p.spent) \(p.currency)")
  }
}
