import SwiftUI
import WebKit
import SuslikKit

/// The sheet of one sign-in.
public struct ConnectSheetContent: View {
  public let kind: ConnectSheet
  public let model: ConnectionsModel
  public let close: () -> Void

  public var body: some View {
    switch kind {
    // Telegram's and WhatsApp's sign-ins are their history imports: the import's sheet, on that source.
    case .whatsapp: HistoryImportSheet(model: model, only: .whatsapp, polls: false, close: close)
    case .telegram: HistoryImportSheet(model: model, only: .telegram, polls: false, close: close)
    case .history: HistoryImportSheet(model: model, polls: false, close: close)
    case .bot: BotConnectSheet(model: model, close: close)
    }
  }

  public init(kind: ConnectSheet, model: ConnectionsModel, close: @escaping () -> Void) {
    self.kind = kind
    self.model = model
    self.close = close
  }
}

/// A sign-in's progress in its sheet: what the server says now, with a spinner while it works, its mark when it is
/// over, and what went wrong.
public struct ConnectProgress: View {
  public let login: ConnectLogin?
  public let error: String?
  /// What to say before the server has said anything.
  public var starting: String = String(localized: "Starting…")

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let login, login.state == .done {
        SecretsBadge(text: login.message.isEmpty ? String(localized: "Connected") : login.message, tone: .good)
      } else if let login, login.state == .failed {
        SecretsBadge(text: String(localized: "Not connected"), tone: .bad)
        if !login.message.isEmpty {
          Text(PlainText.flow(login.message)).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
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

  public init(login: ConnectLogin?, error: String?, starting: String = String(localized: "Starting…")) {
    self.login = login
    self.error = error
    self.starting = starting
  }
}

// MARK: - WhatsApp

// feature: connect.whatsapp
/// A sign-in page in a web view with a fresh cookie store that lives in memory only; hands over the one cookie it
/// waits for once the page sets it, then empties the store. Google's for the WhatsApp backup (its `oauth_token`), or,
/// given [cookie], an extension's embedded-web sign-in page (that cookie, set by the page's host: WebSignIn).
// feature: connect.extensions
@MainActor public struct GoogleSignInView {
  public let url: URL
  /// nil: the WhatsApp backup's sign-in (WhatsAppSignIn); else the cookie of this name.
  public var cookie: String?
  public let token: @MainActor (String) -> Void

  public func makeCoordinator() -> Coordinator {
    let url = url
    let pick: @MainActor ([HTTPCookie]) -> String?
    if let name = cookie { pick = { WebSignIn.cookie(name, in: $0, for: url) } } else { pick = { WhatsAppSignIn.token(in: $0) } }
    return Coordinator(pick: pick, token: token)
  }

  func make(_ coordinator: Coordinator) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: .zero, configuration: config)
    coordinator.store = config.websiteDataStore
    config.websiteDataStore.httpCookieStore.add(coordinator)
    view.load(URLRequest(url: url))
    return view
  }

  static func dismantle(_ view: WKWebView, coordinator: Coordinator) {
    view.stopLoading()
    coordinator.wipe()
  }

  @MainActor public final class Coordinator: NSObject, WKHTTPCookieStoreObserver {
    let pick: @MainActor ([HTTPCookie]) -> String?
    let token: @MainActor (String) -> Void
    var store: WKWebsiteDataStore?
    private var done = false
    init(pick: @escaping @MainActor ([HTTPCookie]) -> String?, token: @escaping @MainActor (String) -> Void) { self.pick = pick; self.token = token }

    public func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
      Task { @MainActor in
        guard !self.done else { return }
        let cookies = await cookieStore.allCookies()
        guard !self.done, let t = self.pick(cookies) else { return }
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

  public init(url: URL, token: @escaping @MainActor (String) -> Void) {
    self.url = url
    self.token = token
  }

  /// The page at [url], waiting for the cookie [cookie] its host sets.
  public init(url: URL, cookie: String, token: @escaping @MainActor (String) -> Void) {
    self.url = url
    self.cookie = cookie
    self.token = token
  }
}

// MARK: - Telegram bot

// feature: connect.bot
/// The Telegram bot: the token @BotFather gave, then one message to the bot from his Telegram, which makes him its
/// owner.
public struct BotConnectSheet: View {
  public let model: ConnectionsModel
  public let close: () -> Void
  @State private var token = SecretEntry()
  @State private var started = false

  public var body: some View {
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
          Button("Open \(url.lastPathComponent.isEmpty ? url.absoluteString : "@" + url.lastPathComponent) in Telegram") { Platform.open(url) }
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

  public init(model: ConnectionsModel, close: @escaping () -> Void) {
    self.model = model
    self.close = close
  }
}

// The web view in each platform's wrapper (the page and its cookie watch are GoogleSignInView's own).
#if os(macOS)
extension GoogleSignInView: NSViewRepresentable {
  public func makeNSView(context: Context) -> WKWebView { make(context.coordinator) }
  public func updateNSView(_ view: WKWebView, context: Context) {}
  public static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view, coordinator: coordinator) }
}
#else
extension GoogleSignInView: UIViewRepresentable {
  public func makeUIView(context: Context) -> WKWebView { make(context.coordinator) }
  public func updateUIView(_ view: WKWebView, context: Context) {}
  public static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view, coordinator: coordinator) }
}
#endif
