import SwiftUI
import SuslikKit

// feature: connect.list
/// "Import my history" (HistoryImportFlow): one sheet that asks only what the server needs, from the choice of sources
/// to "importing". Offered in Settings ▸ Connections (its own row, and the Telegram and WhatsApp rows open it on their
/// source), at the end of the first run (SetupDoneView) and in the memory import's section (MemoryImportOptIns).
///
/// Built from the shared pieces of Settings (SecretsSheet, SecretsBadge, PairQR) like the rest of Connections
/// (ConnectionsGuardTests).

/// The state of a source's history import, in a word and its mark.
public struct HistoryBadge: View {
  public let history: Connection.History?
  public var probe: String?

  public var body: some View {
    let b = Self.badge(history)
    // Why it stopped, where there is no room to say it under the badge.
    SecretsBadge(text: b.text, tone: b.tone, probe: probe)
      .help(history.map { $0.message == b.text ? "" : PlainText.flow($0.message) } ?? "")
  }

  /// What the server's history state is: its sign-in and its backup (the copy of his chats on his server). Whether it
  /// is in memory is the memory source's own state, never this one's: "done" is when the backup finished.
  public static func badge(_ h: Connection.History?) -> (text: String, tone: SecretsBadge.Tone) {
    switch h?.state ?? .off {
    case .off: (String(localized: "Not imported"), .off)
    case .connecting: (String(localized: "Signing in"), .off)
    case .importing: (String(localized: "Backing up"), .busy)
    case .done: (String(localized: "Backed up"), .good)
    case .failed: (String(localized: "Backup stopped"), .bad)
    }
  }

  /// The source's name in the choice ("Telegram", not the connection's "Telegram account").
  public static func name(_ s: HistorySource) -> String {
    switch s {
    case .telegram: "Telegram"
    case .whatsapp: "WhatsApp"
    }
  }

  public init(history: Connection.History?, probe: String? = nil) {
    self.history = history
    self.probe = probe
  }
}

/// "Your chat history": what it does, each source's state, and Import My History… (Settings ▸ Connections' first row
/// and the first run's card).
public struct HistoryImportEntry: View {
  public let model: ConnectionsModel
  /// The sheet follows the list itself (a host that does not poll it: the first run).
  public var sheetPolls: Bool = false
  @State private var open = false

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Your Telegram and WhatsApp chats, in Suslik's memory. Signing in is all it takes: the import starts by itself, and the inbox tells you when it is done.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("history entry text")
      // Side by side when they fit, one under the other when not.
      let states = ForEach(HistorySource.allCases) { s in
        HStack(spacing: 6) {
          Text(HistoryBadge.name(s)).font(.callout)
          HistoryBadge(history: model[s.rawValue]?.history, probe: "history entry \(s.rawValue)")
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 18) {
          states
          Spacer(minLength: 8)
          button
        }
        // (Longer words, in Russian: the states on one line, the button under them.)
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 18) { states }
          button
        }
        VStack(alignment: .leading, spacing: 6) {
          states
          button
        }
      }
    }
    .sheet(isPresented: $open) { HistoryImportSheet(model: model, polls: sheetPolls) { open = false } }
  }

  private var button: some View { Button("Import My History…") { open = true } }

  public init(model: ConnectionsModel, sheetPolls: Bool = false) {
    self.model = model
    self.sheetPolls = sheetPolls
  }
}

/// One source in the choice: ticked when chosen (and for good once it is signed in), the server's opt-in sentence as
/// it is, and its history's state.
public struct HistorySourceRow: View {
  public let source: HistorySource
  public let connection: Connection?
  public let chosen: Bool
  public let signedIn: Bool
  public let toggle: () -> Void

  public var body: some View {
    // Not disabled when signed in: a disabled checkbox greys its words below 4.5:1. It stays ticked instead.
    Toggle(isOn: Binding(get: { chosen || signedIn }, set: { _ in toggle() })) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(HistoryBadge.name(source)).fontWeight(.semibold).contrastProbe("choose \(source.rawValue) name")
          HistoryBadge(history: connection?.history, probe: "choose \(source.rawValue) badge")
        }
        if let blurb = connection?.blurb, !blurb.isEmpty {
          Text(blurb).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("choose \(source.rawValue) blurb")
        }
      }
      .padding(.leading, 2)
    }
    .choiceToggle()
    .accessibilityHint(signedIn ? Text("Signed in already: its chats are being backed up.") : Text(""))
  }

  public init(source: HistorySource, connection: Connection?, chosen: Bool, signedIn: Bool, toggle: @escaping () -> Void) {
    self.source = source
    self.connection = connection
    self.chosen = chosen
    self.signedIn = signedIn
    self.toggle = toggle
  }
}

/// The sheet: the choice, then each chosen source's sign-in, then what they import.
public struct HistoryImportSheet: View {
  @State private var flow: HistoryImportFlow
  /// The sheet reads the list while it is open (its host does not).
  public let polls: Bool
  public let close: () -> Void
  @State private var password = SecretEntry()
  @State private var key = SecretEntry()
  @State private var macCode = ""

  /// [only]: a connection's own row, on its source (no choice to make); [phone]: another WhatsApp phone's number (its
  /// row's Sign In…), straight to Google's sign-in for the account it backs up to.
  public init(model: ConnectionsModel, only: HistorySource? = nil, phone: String? = nil, polls: Bool = true, close: @escaping () -> Void) {
    let demo = model.backend is DemoBackend
    let secrets = SecretsModel(backend: model.backend, signer: demo ? DemoSigner.shared : MacKeySigner())
    _flow = State(initialValue: HistoryImportFlow(connections: model, secrets: secrets, only: only, phone: phone, demoSetUpCode: demo ? DemoSecrets.code : nil))
    self.polls = polls; self.close = close
  }

  /// For pictures and tests: a flow already at its step.
  public init(flow: HistoryImportFlow, polls: Bool = false, close: @escaping () -> Void = {}) {
    _flow = State(initialValue: flow)
    self.polls = polls; self.close = close
  }

  private var m: ConnectionsModel { flow.connections }
  private var demo: Bool { m.backend is DemoBackend }

  public var body: some View {
    let (action, canAct) = self.action
    SecretsSheet(title: title, width: flow.step == .whatsappGoogle && flow.googlePage != nil ? 560 : 480,
                 action: action, canAct: canAct, act: act,
                 closeTitle: flow.step == .importing ? nil : action == nil ? String(localized: "Cancel") : nil, close: finish) {
      switch flow.step {
      case .choose: choose
      case .telegram: telegram
      case .whatsappKey: whatsAppKey
      case .setUpMac: setUpMac
      case .whatsappAccount: whatsAppAccount
      case .whatsappGoogle: google
      case .importing: importing
      }
    }
    .task { await flow.load() }
    .task { if polls { await m.poll() } }
    // What he typed (a password, the key, a code) does not outlive the sheet.
    .onDisappear { password.clear(); key.clear(); macCode = ""; flow.close(); if polls { m.stop() } }
  }

  private var title: String {
    switch flow.step {
    case .choose: String(localized: "Import My History")
    case .telegram: String(localized: "Sign In to Telegram")
    case .whatsappKey: String(localized: "Your WhatsApp Backup Key")
    case .setUpMac: String(localized: "Set Up This Mac")
    case .whatsappAccount: String(localized: "Your WhatsApp Backup's Google Account")
    case .whatsappGoogle: String(localized: "Sign In to Google")
    case .importing: String(localized: "Importing Your History")
    }
  }

  private var telegramLogin: ConnectLogin? { m.login("telegram") }
  private var whatsAppLogin: ConnectLogin? { m.login("whatsapp") }

  /// The step's one button (nil: none, the sheet shows Cancel or Done alone) and whether it can be pressed.
  private var action: (String?, Bool) {
    switch flow.step {
    case .choose: (String(localized: "Continue"), flow.canContinue)
    case .telegram:
      switch telegramLogin?.state {
      case .password?: (String(localized: "Sign In"), !password.value.isEmpty)
      case .failed?, .cancelled?: (String(localized: "Start Again"), true)
      default: (nil, true)
      }
    case .whatsappKey: (String(localized: "Continue"), ConnectFormat.WhatsAppKey(key.value).value != nil && !flow.working)
    case .setUpMac: (String(localized: "Set Up"), macCode.filter(\.isNumber).count == 6 && !flow.working)
    case .whatsappAccount: (String(localized: "Continue"), flow.accountReady && !flow.working)
    case .whatsappGoogle:
      flow.googlePage == nil && [.failed, .cancelled].contains(whatsAppLogin?.state) ? (String(localized: "Sign In Again"), true) : (nil, true)
    case .importing: (nil, true)
    }
  }

  private func act() {
    switch flow.step {
    case .choose: flow.next()
    case .telegram:
      if telegramLogin?.state == .password { Task { await flow.sendPassword(password) } } else { password.clear(); flow.restartTelegram() }
    case .whatsappKey: Task { await flow.typeKey(key) }
    case .setUpMac:
      let c = macCode.filter(\.isNumber)
      macCode = ""
      Task { await flow.setUpMac(code: c, name: Platform.deviceName) }
    case .whatsappAccount: Task { await flow.continueAccount() }
    case .whatsappGoogle: flow.retryWhatsApp()
    case .importing: break
    }
  }

  private func finish() {
    password.clear(); key.clear(); macCode = ""
    flow.close()
    close()
  }

  // MARK: the steps

  @ViewBuilder private var choose: some View {
    Text("Suslik reads your chats into its memory, so it knows who said what and when. Pick where from: signing in is all it takes, and the import starts by itself.")
      .fixedSize(horizontal: false, vertical: true).contrastProbe("choose intro")
    VStack(alignment: .leading, spacing: 14) {
      ForEach(HistorySource.allCases) { s in
        HistorySourceRow(source: s, connection: m[s.rawValue], chosen: flow.chosen.contains(s), signedIn: flow.signedIn(s)) { flow.toggle(s) }
      }
    }
    .padding(.vertical, 4)
    if let p = m.loadProblem { Text(PlainText.flow(p.message)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
  }

  // feature: connect.telegram
  @ViewBuilder private var telegram: some View {
    let login = telegramLogin
    switch login?.state {
    case .qr?:
      // The Mac's own words, not the server's ("open the link…"): the link is a button here, and only when Telegram is
      // on this Mac to open it.
      Text("Scan this code in Telegram on your phone: Settings ▸ Devices ▸ Link Desktop Device.")
        .fixedSize(horizontal: false, vertical: true).contrastProbe("telegram qr message")
      if let qr = login?.qr {
        HStack { Spacer(); PairQR(matrix: qr.modules, points: 220, frameName: "telegram-qr", label: String(localized: "QR code to sign in to Telegram")); Spacer() }
      }
      // Telegram on this Mac opens the link itself and asks to log Suslik in: no phone needed.
      if let link = login?.link, Platform.canOpen(link) {
        HStack { Spacer(); Button("Open in Telegram on This Mac") { if let u = flow.openLink() { Platform.open(u) } }; Spacer() }
      }
      Text("A new code comes by itself every half minute. The import starts as soon as Telegram lets Suslik in.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("telegram qr note")
    case .password?:
      Text(login?.message.isEmpty == false ? login!.message : String(localized: "Your Telegram account has a cloud password. Enter it here to finish signing in."))
        .fixedSize(horizontal: false, vertical: true).contrastProbe("telegram password message")
      SecureField("Cloud password", text: $password.value).textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
        .onSubmit { Task { await flow.sendPassword(password) } }
      if let h = login?.hint, !h.isEmpty {
        Text("Hint: \(h)").font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("telegram hint")
      }
      Text("Sent once to your server, never kept on this Mac.").font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("telegram kept")
      if let e = m.errors["telegram"] { Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
    default:
      ConnectProgress(login: login, error: m.errors["telegram"], starting: String(localized: "Asking Telegram for a code…"))
    }
  }

  // feature: connect.whatsapp
  /// Where the key is, in WhatsApp's own words, one step a line.
  public static let keySteps: [String] = [
    String(localized: "On your phone, open WhatsApp ▸ Settings ▸ Chats ▸ Chat backup ▸ End-to-end encrypted backup."),
    String(localized: "Turn it on and tap “Use 64-digit encryption key instead” (WhatsApp’s name for the 64-character key). On with a password? Turn it off and on again with the key: a backup locked by a password cannot be read."),
    String(localized: "Copy the key, or write it down, and finish. Then tap Back Up, so the backup in Google Drive uses this key."),
    String(localized: "Paste the key here. Spaces, dashes and line breaks are fine."),
  ]

  @ViewBuilder private var whatsAppKey: some View {
    Text("Your WhatsApp backup is locked with a 64-character key. Suslik needs it to read the backup; it goes to your server only, signed on this Mac.")
      .fixedSize(horizontal: false, vertical: true).contrastProbe("key intro")
    ConnectSteps(steps: Self.keySteps, probe: "key step")
    HStack(spacing: 8) {
      PasteButton(payloadType: String.self) { strings in
        Task { @MainActor in await flow.pasteKey(strings.first) }
      }
      .disabled(flow.working)
      SecureField("Or type the 64-character key", text: $key.value).textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
        .onSubmit { if ConnectFormat.WhatsAppKey(key.value).value != nil { Task { await flow.typeKey(key) } } }
    }
    keyStatus
  }

  @ViewBuilder private var keyStatus: some View {
    if flow.working {
      HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Saving the key on your server…").foregroundStyle(SecretsBadge.quietText) }
        .font(.callout)
    } else if let p = flow.problem {
      Text(Self.words(p)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
        .contrastProbe("key problem")
    } else {
      let typed = ConnectFormat.WhatsAppKey(key.value)
      Group {
        switch typed {
        case .characters(let n): Text("\(n) of 64 characters.").foregroundStyle(SecretsBadge.quietText)
        case .notAKey: Text("The key is 0-9 and a-f only.").foregroundStyle(SecretsBadge.warnText)
        case .key: Text("64 characters: Continue saves the key.").foregroundStyle(SecretsBadge.quietText)
        case .empty: Text("Paste saves the key at once. Saving asks for Touch ID or your password.").foregroundStyle(SecretsBadge.quietText)
        }
      }
      .font(.caption).fixedSize(horizontal: false, vertical: true).contrastProbe("key hint")
    }
  }

  public static func words(_ p: HistoryImportFlow.Problem) -> String {
    switch p {
    case .nothingPasted: String(localized: "There was nothing to paste. Copy the 64-character key first.")
    case .characters(let n): String(localized: "That is \(n) characters; the key is 64. Copy all of it and paste again.")
    case .notAKey: String(localized: "That is not the key: it is 64 characters, 0-9 and a-f.")
    case .notConfirmed: String(localized: "Not saved: it was not confirmed. Try again.")
    case .refused(let m): m.isEmpty ? String(localized: "Your server did not take it. Try again.") : KeyNames.words(in: m)
    }
  }

  @ViewBuilder private var setUpMac: some View {
    Text("Saving the key changes your server's secrets, which only a Mac you set up can do. Set this one up once: type the 6-digit code from your authenticator app.")
      .fixedSize(horizontal: false, vertical: true).contrastProbe("set up intro")
    TextField("Authenticator code", text: $macCode).textFieldStyle(.roundedBorder).font(.title3.monospacedDigit())
      .textContentType(.oneTimeCode).autocorrectionDisabled()
    if flow.working { ProgressView().controlSize(.small) }
    if let p = flow.problem { Text(Self.words(p)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
  }

  @ViewBuilder private var whatsAppAccount: some View {
    @Bindable var flow = flow
    let linked = (m["google"]?.accounts ?? []).contains { $0.email == flow.email && !$0.email.isEmpty }
    Text("The Google account your WhatsApp backs up to, and your WhatsApp number. Google's own sign-in comes next.")
      .fixedSize(horizontal: false, vertical: true).contrastProbe("account intro")
    TextField("Google account of the backup", text: $flow.email).textFieldStyle(.roundedBorder).autocorrectionDisabled()
      .textContentType(.emailAddress)
    if linked {
      Text("From your linked Google account. Change it if your backup goes to another one.")
        .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("account linked")
    }
    TextField("Your WhatsApp number", text: $flow.numbers).textFieldStyle(.roundedBorder).autocorrectionDisabled()
      .onSubmit { Task { await flow.continueAccount() } }
    Text("With the country code, e.g. +44 7700 900123. Several numbers: separate them with commas.")
      .font(.caption).foregroundStyle(!flow.numbers.isEmpty && ConnectFormat.numbers(flow.numbers) == nil ? SecretsBadge.warnText : SecretsBadge.quietText)
      .fixedSize(horizontal: false, vertical: true).contrastProbe("account hint")
    if flow.working {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(whatsAppLogin.flatMap { $0.finished || $0.message.isEmpty ? nil : $0.message } ?? String(localized: "Starting the WhatsApp sign-in…"))
          .foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      }
      .font(.callout)
    }
    if let e = m.errors["whatsapp"] { Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
  }

  @ViewBuilder private var google: some View {
    if let page = flow.googlePage {
      Text("Sign in to Google below, as an Android phone does: WhatsApp's backup can be read no other way. This closes by itself once Google lets Suslik in.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("google note")
      Group {
        if demo { DemoGoogleSignIn { flow.googleToken($0) } } else { GoogleSignInView(url: page) { flow.googleToken($0) } }
      }
      .frame(height: 520)
      .border(Color.separatorLine)
    } else {
      ConnectProgress(login: whatsAppLogin, error: m.errors["whatsapp"], starting: String(localized: "Checking Google's sign-in…"))
    }
  }

  @ViewBuilder private var importing: some View {
    Text("Suslik imports your history by itself and tells you in the inbox when it is done. New messages follow every day.")
      .fixedSize(horizontal: false, vertical: true).contrastProbe("importing intro")
    VStack(alignment: .leading, spacing: 12) {
      ForEach(HistorySource.allCases.filter { flow.chosen.contains($0) }) { s in
        let h = flow.history(s)
        VStack(alignment: .leading, spacing: 3) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(HistoryBadge.name(s)).fontWeight(.semibold)
            HistoryBadge(history: h, probe: "importing \(s.rawValue) badge")
          }
          if let message = h?.message, !message.isEmpty {
            Text(message).font(.callout).foregroundStyle(h?.state == .failed ? SecretsBadge.badText : SecretsBadge.quietText)
              .fixedSize(horizontal: false, vertical: true).contrastProbe("importing \(s.rawValue) message")
          }
        }
      }
    }
    .padding(.vertical, 4)
  }
}

/// Short steps, numbered, one under the other (where WhatsApp's key is; a connector's way to its token).
struct ConnectSteps: View {
  let steps: [String]
  /// Each step's words are measured as "<probe> <n>" in `--captures`.
  var probe: String

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(verbatim: "\(i + 1).").monospacedDigit().frame(width: 18, alignment: .trailing)
          Text(step).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .contrastProbe("\(probe) \(i + 1)")
      }
    }
  }
}

/// The demo's stand-in for Google's page (the demo has no Google account): it says what goes here and signs in by
/// itself a moment later, as Google's cookie would.
private struct DemoGoogleSignIn: View {
  public let token: @MainActor (String) -> Void

  public var body: some View {
    VStack(spacing: 10) {
      Image(systemName: "person.crop.circle.badge.checkmark").font(.system(size: 40)).foregroundStyle(.secondary)
      Text("Google's sign-in page shows here.").font(.headline)
      Text("In the demo, Suslik signs in by itself in a moment.").font(.callout).foregroundStyle(SecretsBadge.quietText)
        .contrastProbe("demo google note")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task {
      try? await Task.sleep(nanoseconds: 5_000_000_000)
      if !Task.isCancelled { token("demo-demo-demo") }
    }
  }
}
