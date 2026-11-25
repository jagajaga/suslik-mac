import AppKit
import SwiftUI
import WebKit
import SuslikKit

/// The sheet of one sign-in.
struct ConnectSheetContent: View {
  let kind: ConnectSheet
  let model: ConnectionsModel
  let close: () -> Void

  var body: some View {
    switch kind {
    case .google: GoogleConnectSheet(model: model, close: close)
    case .whatsapp: WhatsAppConnectSheet(model: model, close: close)
    case .telegram: TelegramConnectSheet(model: model, close: close)
    case .bot: BotConnectSheet(model: model, close: close)
    }
  }
}

/// A sign-in's progress in its sheet: what the server says now, with a spinner while it works, its mark when it is
/// over, and what went wrong.
struct ConnectProgress: View {
  let login: ConnectLogin?
  let error: String?
  /// What to say before the server has said anything.
  var starting: String = String(localized: "Starting…")

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let login, login.state == .done {
        SecretsBadge(text: login.message.isEmpty ? String(localized: "Connected") : login.message, tone: .good)
      } else if let login, login.state == .failed {
        SecretsBadge(text: String(localized: "Not connected"), tone: .bad)
        if !login.message.isEmpty {
          Text(login.message).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .contrastProbe("failure")
        }
      } else if login?.state == .cancelled {
        SecretsBadge(text: String(localized: "Cancelled"), tone: .off)
      } else {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(login?.message.isEmpty == false ? login!.message : starting).fixedSize(horizontal: false, vertical: true)
        }
      }
      if let error { Text(error).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Google

// feature: connect.google
/// A Google account for Gmail and Calendar: its nickname, then Google's consent page in the system browser. Google
/// sends the browser back to a listener of this app on 127.0.0.1 (LoopbackListener), whose code and state go to the
/// server; the server links the account.
struct GoogleConnectSheet: View {
  let model: ConnectionsModel
  let close: () -> Void
  @State private var label = ""
  @State private var started = false
  @State private var consent: URL?
  @State private var work: Task<Void, Never>?
  @State private var listener: LoopbackListener?

  var body: some View {
    let l = SecretsLabel.normalize(label)
    let ok = SecretsLabel.valid(l)
    let login = started ? model.logins["google"] : nil
    let over = login?.finished ?? false
    SecretsSheet(title: String(localized: "Connect a Google Account"), action: started ? nil : String(localized: "Continue in Browser"),
                 canAct: ok, act: { start(l) }, closeTitle: started && !over ? String(localized: "Cancel") : nil, close: finish) {
      if !started {
        Text("Your assistant reads this account's Gmail and Calendar. Google asks you to allow it in your browser; then come back here.")
          .foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("google intro")
        TextField("Nickname (e.g. personal or work)", text: $label).textFieldStyle(.roundedBorder).autocorrectionDisabled()
        Text("Lowercase letters, digits and _, up to 16. Not your email: it names the account on your server.")
          .font(.caption).foregroundStyle(!label.isEmpty && !ok ? SecretsBadge.warnText : SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("google hint")
        if let c = model["google"], !c.accounts.isEmpty {
          Text("Connected now: \(c.accounts.map { $0.label.isEmpty ? $0.email : "\($0.label) (\($0.email))" }.joined(separator: ", "))")
            .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("google accounts")
        }
        if let e = model.errors["google"] { Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
      } else {
        ConnectProgress(login: login, error: model.errors["google"], starting: String(localized: "Opening Google's page in your browser…"))
        if login?.state == .openURL, let consent {
          Button("Open the Page Again") { NSWorkspace.shared.open(consent) }
        }
      }
    }
    .onDisappear { stop() }
  }

  private func start(_ label: String) {
    started = true
    let expected = ExpectedState()
    let listener = LoopbackListener(expectedState: { expected.value }, page: { r in
      switch r {
      case .code: LoopbackRedirect.page(title: String(localized: "You can go back to Suslik"), body: String(localized: "Suslik is linking your Google account. You can close this tab."))
      case .denied: LoopbackRedirect.page(title: String(localized: "Google did not allow it"), body: String(localized: "Nothing was linked. You can close this tab and try again in Suslik."))
      default: LoopbackRedirect.page(title: String(localized: "This sign-in is out of date"), body: String(localized: "Start it again in Suslik."))
      }
    })
    self.listener = listener
    work = Task {
      do {
        let port = try await listener.start()
        guard await model.start("google", ["label": label, "redirectUri": LoopbackListener.redirectURI(port: port)]) != nil else {
          listener.stop(); started = false; return
        }
        guard let l = await model.page("google"), let url = l.url, !l.finished else { listener.stop(); return }
        expected.value = LoopbackRedirect.state(of: url)
        consent = url
        NSWorkspace.shared.open(url)
        let r = await listener.redirect()
        listener.stop()
        guard !Task.isCancelled else { return }
        switch r {
        case .code(let code, let state):
          await model.answer("google") { try await model.backend.sendGoogleCode(state: state, code: code) }
        case .denied(let why):
          model.errors["google"] = why == "access_denied" ? String(localized: "Google sign-in was cancelled. Nothing was linked.")
                                                          : String(localized: "Google did not link the account (\(why)).")
          await model.cancel("google")
        case .stateMismatch:
          model.errors["google"] = String(localized: "That answer came from another sign-in. Start again.")
          await model.cancel("google")
        case .ignore: break
        }
      } catch {
        model.errors["google"] = String(localized: "Suslik could not wait for Google's answer on this Mac.")
      }
    }
  }

  private func finish() {
    let running = started && !(model.logins["google"]?.finished ?? true)
    stop()
    if running { Task { await model.cancel("google") } }
    close()
  }

  private func stop() {
    work?.cancel(); work = nil
    listener?.stop(); listener = nil
    model.unfollow("google")
  }
}

/// The consent page's state, known only once the server answered (after the listener started).
private final class ExpectedState: @unchecked Sendable {
  private let lock = NSLock()
  private var v: String?
  var value: String? {
    get { lock.withLock { v } }
    set { lock.withLock { v = newValue } }
  }
}

// MARK: - WhatsApp

// feature: connect.whatsapp
/// The WhatsApp backup's Google account: its email and his WhatsApp numbers, then Google's own sign-in in a web view of
/// this sheet, with a cookie store of its own that is never written to disk. Once Google sets `oauth_token`, the view
/// closes, its store is wiped and the token goes to the server (and nowhere else).
struct WhatsAppConnectSheet: View {
  let model: ConnectionsModel
  let close: () -> Void
  @State private var email = ""
  @State private var numbers = ""
  @State private var started = false
  @State private var page: URL?
  @State private var sent = false

  var body: some View {
    let normalized = ConnectFormat.numbers(numbers)
    let ok = ConnectFormat.validEmail(email) && normalized != nil
    let login = started ? model.logins["whatsapp"] : nil
    let over = login?.finished ?? false
    SecretsSheet(title: String(localized: "Connect the WhatsApp Backup"), width: page != nil && !sent ? 560 : 460,
                 action: started ? nil : String(localized: "Continue"), canAct: ok,
                 act: { start(email.trimmingCharacters(in: .whitespaces), normalized ?? "") },
                 closeTitle: started && !over ? String(localized: "Cancel") : nil, close: finish) {
      if !started {
        Text("Your assistant reads the WhatsApp chats your phone backs up to Google Drive. Sign in to the Google account the backup goes to.")
          .foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("whatsapp intro")
        TextField("Google account of the backup", text: $email).textFieldStyle(.roundedBorder).autocorrectionDisabled()
          .textContentType(.emailAddress)
        TextField("Your WhatsApp number", text: $numbers).textFieldStyle(.roundedBorder).autocorrectionDisabled()
        Text("With the country code, e.g. +44 7700 900123. Several numbers: separate them with commas.")
          .font(.caption).foregroundStyle(!numbers.isEmpty && normalized == nil ? SecretsBadge.warnText : SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("whatsapp hint")
        if let e = model.errors["whatsapp"] { Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
      } else if let page, !sent {
        Text("Sign in to Google below. This window closes by itself once Google lets Suslik in.")
          .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        GoogleSignInView(url: page) { token in send(token) }
          .frame(height: 560)
          .border(Color(nsColor: .separatorColor))
      } else {
        ConnectProgress(login: login, error: model.errors["whatsapp"])
      }
    }
    .onDisappear { model.unfollow("whatsapp") }
  }

  private func start(_ email: String, _ numbers: String) {
    started = true
    Task {
      guard await model.start("whatsapp", ["email": email, "numbers": numbers]) != nil else { started = false; return }
      guard let l = await model.page("whatsapp"), !l.finished else { return }
      // Google's own page only, whatever the answer names.
      page = l.url?.host() == "accounts.google.com" ? l.url : WhatsAppSignIn.setupURL
    }
  }

  private func send(_ token: String) {
    guard !sent else { return }
    sent = true
    Task { await model.answer("whatsapp") { try await model.backend.sendWhatsAppToken(token) } }
  }

  private func finish() {
    let running = started && !(model.logins["whatsapp"]?.finished ?? true)
    model.unfollow("whatsapp")
    if running { Task { await model.cancel("whatsapp") } }
    close()
  }
}

/// Google's sign-in page in a web view with a fresh cookie store that lives in memory only; hands over the
/// `oauth_token` cookie once Google sets it, then empties the store.
struct GoogleSignInView: NSViewRepresentable {
  let url: URL
  let token: @MainActor (String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(token: token) }

  func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: .zero, configuration: config)
    context.coordinator.store = config.websiteDataStore
    config.websiteDataStore.httpCookieStore.add(context.coordinator)
    view.load(URLRequest(url: url))
    return view
  }

  func updateNSView(_ view: WKWebView, context: Context) {}

  static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
    view.stopLoading()
    coordinator.wipe()
  }

  @MainActor final class Coordinator: NSObject, WKHTTPCookieStoreObserver {
    let token: @MainActor (String) -> Void
    var store: WKWebsiteDataStore?
    private var done = false
    init(token: @escaping @MainActor (String) -> Void) { self.token = token }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
      Task { @MainActor in
        guard !self.done else { return }
        let cookies = await cookieStore.allCookies()
        guard !self.done, let t = WhatsAppSignIn.token(in: cookies) else { return }
        self.done = true
        self.token(t)
        self.wipe()
      }
    }

    /// Everything the page left (cookies, storage, cache) is removed.
    func wipe() {
      guard let store else { return }
      store.httpCookieStore.remove(self)
      store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
      self.store = nil
    }
  }
}

// MARK: - Telegram account

// feature: connect.telegram
/// The Telegram backup's sign-in: a QR code to scan in Telegram (a new one comes by itself), or, instead, his phone
/// number and the login code Telegram sends (pasted as the whole message if he likes); then the account's two-step
/// password when it has one. A failure shows Telegram's reason as it is, with Start Again.
struct TelegramConnectSheet: View {
  let model: ConnectionsModel
  let close: () -> Void
  @State private var password = SecretEntry()
  @State private var code = SecretEntry()
  @State private var phone = ""
  /// The phone number form is shown (before its sign-in starts, and again after one failed).
  @State private var askingPhone: Bool
  /// This sheet's sign-in is by phone number: Start Again goes back to the number.
  @State private var byPhone: Bool

  /// [phone]: open on the phone number form; [byPhone]: the sign-in shown is one by phone number (the captures and
  /// tests; the sheet itself opens on the QR code).
  init(model: ConnectionsModel, close: @escaping () -> Void, phone: Bool = false, byPhone: Bool = false) {
    self.model = model; self.close = close
    _askingPhone = State(initialValue: phone)
    _byPhone = State(initialValue: phone || byPhone)
  }

  var body: some View {
    let login = model.logins["telegram"] ?? model["telegram"]?.login
    let state = askingPhone ? nil : login?.state
    let over = !askingPhone && (login?.finished ?? false)
    let number = ConnectFormat.telegramPhone(phone)
    let typedCode = ConnectFormat.telegramCode(code.value)
    let (action, canAct): (String?, Bool) = switch state {
    case _ where askingPhone: (String(localized: "Send Code"), number != nil)
    case .code?: (String(localized: "Sign In"), typedCode != nil)
    case .password?: (String(localized: "Sign In"), !password.value.isEmpty)
    case .failed?, .cancelled?: (String(localized: "Start Again"), true)
    default: (nil, true)
    }
    SecretsSheet(title: String(localized: "Sign In to Telegram"), width: 440, action: action, canAct: canAct,
                 act: { act(state, number: number, code: typedCode) },
                 closeTitle: !over ? String(localized: "Cancel") : state == .done ? nil : String(localized: "Close"),
                 close: { finish(over: over) }) {
      if askingPhone {
        Text("Type the phone number of your Telegram account. Telegram sends a login code to the Telegram app, or by SMS.")
          .fixedSize(horizontal: false, vertical: true)
        TextField("Phone number, e.g. +44 7700 900123", text: $phone).textFieldStyle(.roundedBorder).autocorrectionDisabled()
          .textContentType(.telephoneNumber).onSubmit { if let number { act(nil, number: number, code: nil) } }
        Text("With the country code. Spaces, dashes and brackets are fine.")
          .font(.caption).foregroundStyle(!phone.isEmpty && number == nil ? SecretsBadge.warnText : SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("telegram phone hint")
        if let e = model.errors["telegram"] { Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
        Button("Use a QR Code Instead") { useQR() }.buttonStyle(.link)
      } else {
        switch state {
        case .qr?:
          Text("On your phone, open Telegram ▸ Settings ▸ Devices ▸ Link Desktop Device, and scan this code.")
            .fixedSize(horizontal: false, vertical: true)
          if let qr = login?.qr {
            HStack { Spacer(); PairQR(matrix: qr.modules, points: 230, frameName: "telegram-qr", label: String(localized: "QR code to sign in to Telegram")); Spacer() }
          }
          Text("A new code comes by itself every half minute. Suslik signs in as a linked device, like Telegram on a computer.")
            .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("telegram qr note")
          // Telegram on this Mac cannot scan its own screen; nor can a phone without a second device.
          Button("Sign In with Phone Number Instead") { usePhone() }.buttonStyle(.link)
        case .code?:
          Text(login?.message.isEmpty == false ? login!.message : String(localized: "Telegram sent you a login code. Type or paste it here."))
            .fixedSize(horizontal: false, vertical: true)
          TextField("Login code", text: $code.value).textFieldStyle(.roundedBorder).textContentType(.oneTimeCode).autocorrectionDisabled()
            .onSubmit { if let typedCode { act(.code, number: nil, code: typedCode) } }
          Group {
            if let typedCode, typedCode != code.value.trimmingCharacters(in: .whitespacesAndNewlines) {
              Text("Code \(typedCode) found in what you pasted.").foregroundStyle(SecretsBadge.quietText)
            } else if !code.value.isEmpty && typedCode == nil {
              Text("A login code is 5 digits.").foregroundStyle(SecretsBadge.warnText)
            } else {
              Text("You can paste Telegram's whole message: Suslik takes the code from it.").foregroundStyle(SecretsBadge.quietText)
            }
          }
          .font(.caption).fixedSize(horizontal: false, vertical: true).contrastProbe("telegram code hint")
          if let e = model.errors["telegram"] { Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
        case .password?:
          Text(login?.message.isEmpty == false ? login!.message : String(localized: "This account has a two-step password: type it to finish."))
            .fixedSize(horizontal: false, vertical: true)
          SecureField("Two-step password", text: $password.value).textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
          if let h = login?.hint, !h.isEmpty {
            Text("Hint: \(h)").font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("telegram hint")
          }
          Text("Sent once to your server, never kept on this Mac.").font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("telegram kept")
          if let e = model.errors["telegram"] { Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
        default:
          ConnectProgress(login: login, error: model.errors["telegram"], starting: String(localized: "Starting the Telegram backup…"))
        }
      }
    }
    .task {
      // A sign-in under way is followed; a failed one stays on the screen with its reason (Start Again); else the QR code.
      if let l = model.login("telegram"), !l.finished { model.follow("telegram") }
      else if !askingPhone && model.login("telegram")?.state != .failed { await model.start("telegram") }
    }
    .onDisappear { password.clear(); code.clear(); model.unfollow("telegram") }
  }

  private func act(_ state: ConnectLogin.State?, number: String?, code typed: String?) {
    if askingPhone {
      guard let number else { return }
      askingPhone = false
      byPhone = true
      Task { if await model.start("telegram", ["method": "phone", "phone": number]) == nil { askingPhone = true } }
      return
    }
    switch state {
    case .code?:
      guard let typed else { return }
      code.clear()
      Task { await model.answer("telegram") { try await model.backend.sendTelegramCode(typed) } }
    case .password?:
      let p = password.value
      password.clear()
      Task { await model.answer("telegram") { try await model.backend.sendTelegramPassword(p) } }
    default:
      // Start Again: the same way as before (the number is kept).
      code.clear(); password.clear()
      if byPhone { model.errors["telegram"] = nil; askingPhone = true } else { useQR() }
    }
  }

  /// From the QR code to the phone number: the QR sign-in is cancelled on the server.
  private func usePhone() {
    askingPhone = true
    byPhone = true
    model.errors["telegram"] = nil
    if let l = model.login("telegram"), !l.finished { Task { await model.cancel("telegram") } }
  }

  private func useQR() {
    askingPhone = false
    byPhone = false
    model.errors["telegram"] = nil
    Task { await model.start("telegram") }
  }

  private func finish(over: Bool) {
    password.clear(); code.clear()
    model.unfollow("telegram")
    if !over, let l = model.login("telegram"), !l.finished { Task { await model.cancel("telegram") } }
    close()
  }
}

// MARK: - Telegram bot

// feature: connect.bot
/// The Telegram bot: the token @BotFather gave, then one message to the bot from his Telegram, which makes him its
/// owner.
struct BotConnectSheet: View {
  let model: ConnectionsModel
  let close: () -> Void
  @State private var token = SecretEntry()
  @State private var started = false

  var body: some View {
    let login = started ? model.logins["bot"] : model.login("bot").flatMap { $0.finished ? nil : $0 }
    let over = login?.finished ?? false
    let form = login == nil && !started
    let verdict = token.value.isEmpty ? SecretFormat.empty : ConnectFormat.validBotToken(token.value) ? .ok : .mismatch
    SecretsSheet(title: String(localized: "Connect the Telegram Bot"),
                 action: form ? String(localized: "Connect") : over && login?.state != .done ? String(localized: "Try Again") : nil,
                 canAct: !form || verdict == .ok, act: { form ? send() : again() },
                 closeTitle: form || over ? nil : String(localized: "Cancel"), close: { finish(running: !form && !over) }) {
      if form {
        Text("In Telegram, open @BotFather, send /newbot and pick a name. It answers with your bot's token; paste it here.")
          .foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("bot intro")
        SecureField("Token from @BotFather", text: $token.value).textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
        Group {
          if verdict == .mismatch { Text("A token looks like 123456789:AAE… (digits, a colon, then 30 or more letters).").foregroundStyle(SecretsBadge.warnText) }
          else { Text("Saving restarts the assistant (about a minute). The token is sent once and never shown again.").foregroundStyle(SecretsBadge.quietText) }
        }
        .font(.caption).fixedSize(horizontal: false, vertical: true).contrastProbe("bot hint")
        if let e = model.errors["bot"] { Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
      } else if login?.state == .waiting, let url = login?.url {
        Text(login?.message.isEmpty == false ? login!.message : String(localized: "Send your bot any message in Telegram: the first one makes you its owner."))
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("Open \(url.lastPathComponent.isEmpty ? url.absoluteString : "@" + url.lastPathComponent) in Telegram") { NSWorkspace.shared.open(url) }
          Spacer()
        }
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Waiting for your message…").foregroundStyle(SecretsBadge.quietText).contrastProbe("bot waiting") }
      } else {
        ConnectProgress(login: login, error: model.errors["bot"], starting: String(localized: "Checking the token with Telegram…"))
      }
    }
    .task { if let l = model.login("bot"), !l.finished { model.follow("bot") } }
    .onDisappear { token.clear(); model.unfollow("bot") }
  }

  private func send() {
    let t = ConnectFormat.botToken(token.value)
    token.clear()
    started = true
    Task { if await model.start("bot", ["token": t]) == nil { started = false } }
  }

  private func again() { model.clearLogin("bot"); started = false }

  private func finish(running: Bool) {
    token.clear()
    model.unfollow("bot")
    if running { Task { await model.cancel("bot") } }
    close()
  }
}
