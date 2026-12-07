import Foundation
import Observation

// feature: connect.list
/// "Import my history": one choice of the sources whose chats go into Suslik's memory (Telegram, WhatsApp), offered in
/// Settings ▸ Connections, at the end of the first run and in the memory import's section. Signing a source in is the
/// opt-in: the server starts its first import at once and says so in the inbox when it is done, so there is no "start
/// import" step here (docs/API.md "Connections", `history`).
///
/// The flow asks only what the server needs: Telegram is its QR code (or its login link opened in Telegram on this Mac)
/// and the cloud password when the account has one; WhatsApp is the backup's 64-character key (pasted; set through the
/// signed Secrets change), the Google account the backup goes to and his number, then Google's own sign-in (the one an
/// Android phone uses: the backup is readable no other way). Its clicks and screens are counted, and the tests pin
/// them (HistoryImportTests), so the way to "importing" cannot quietly grow.
public enum HistorySource: String, CaseIterable, Sendable, Identifiable, Hashable {
  case telegram, whatsapp
  public var id: String { rawValue }
  /// The variable of the key the source needs set first (WhatsApp's backup key), if any.
  public var key: String? { self == .whatsapp ? "WHATSAPP_DECRYPTION_KEY" : nil }
}

@MainActor @Observable
public final class HistoryImportFlow {
  public enum Step: String, Sendable {
    /// Which sources: the ones signed in already ticked.
    case choose
    /// Telegram's QR code and login link, then its cloud password when it asks.
    case telegram
    /// WhatsApp's 64-character key: where to find it, Paste.
    case whatsappKey
    /// Once per Mac: its key for signed changes, with the authenticator code (a Mac set up already never sees it).
    case setUpMac
    /// The Google account the backup goes to (filled in from a linked one) and his WhatsApp number.
    case whatsappAccount
    /// Google's sign-in, in a view of the sheet.
    case whatsappGoogle
    /// Each chosen source's history import, as the server reports it.
    case importing
  }

  /// What went wrong in a step of this flow; the sign-ins' own errors are the connections model's (`errors`).
  public enum Problem: Equatable, Sendable {
    /// Paste found nothing to paste.
    case nothingPasted
    /// Hex characters, but not 64 of them.
    case characters(Int)
    /// Not hex characters and separators.
    case notAKey
    /// The confirmation (Touch ID, the password) was cancelled: nothing was sent.
    case notConfirmed
    /// The server's words.
    case refused(String)
  }

  public private(set) var step: Step = .choose
  public private(set) var chosen: Set<HistorySource> = []
  /// Every screen shown, in order (a step shown again counts again).
  public private(set) var screens: [Step] = [.choose]
  /// His clicks in this app, from the one that opened it: typing (his number, a password) is not a click, nor is
  /// what he does on his phone or on Google's page.
  public private(set) var clicks = 1
  public var email = ""
  public var numbers = ""
  public private(set) var problem: Problem?
  /// A step is being sent (the key, the Mac's set-up, the account).
  public private(set) var working = false
  /// whatsappGoogle: Google's page; nil once its token went to the server.
  public private(set) var googlePage: URL?

  public let connections: ConnectionsModel
  public let secrets: SecretsModel
  /// The source opened on (a connection's own row): no choice to make.
  @ObservationIgnored public let only: HistorySource?
  /// Another WhatsApp phone's number (its row's Sign In…): straight to Google's sign-in for the account it backs up to.
  @ObservationIgnored public let phone: String?
  /// The demo sets its Mac up for signed changes with this code by itself (the owner's Mac is, after its one-time
  /// set-up); nil in the app.
  @ObservationIgnored let demoSetUpCode: String?
  @ObservationIgnored private var queue: [HistorySource] = []
  @ObservationIgnored private var watching: Task<Void, Never>?
  @ObservationIgnored private var preselected = false
  /// The pasted key, only while this Mac is being set up for the change that sets it.
  @ObservationIgnored private var pendingKey: String?

  public init(connections: ConnectionsModel, secrets: SecretsModel, only: HistorySource? = nil, phone: String? = nil, demoSetUpCode: String? = nil) {
    self.connections = connections; self.secrets = secrets; self.only = phone == nil ? only : .whatsapp; self.phone = phone
    self.demoSetUpCode = demoSetUpCode
    if let o = self.only { chosen = [o]; screens = [] }
  }

  /// Reads the connections (when the host has not) and ticks the sources signed in already; opened on one source, its
  /// sign-in starts.
  public func load() async {
    if connections.list == nil { await connections.load() }
    if !preselected {
      preselected = true
      chosen.formUnion(HistorySource.allCases.filter { signedIn($0) || (history($0)?.on ?? false) })
      if phone != nil {
        await signInPhone()
      } else if let only {
        queue = signedIn(only) ? [] : [only]
        advance()
      }
    }
  }

  /// [source] is signed in: its history is importing or imported, it is ticked and cannot be unticked here. (One whose
  /// sign-in is under way is ticked too, and Continue goes back to it.)
  public func signedIn(_ source: HistorySource) -> Bool {
    guard let c = connections[source.rawValue] else { return false }
    return c.state == .connected || [.importing, .done].contains(c.history?.state)
  }

  public func history(_ source: HistorySource) -> Connection.History? { connections[source.rawValue]?.history }

  // MARK: choose

  public func toggle(_ source: HistorySource) {
    guard step == .choose, !signedIn(source) else { return }
    clicks += 1
    if chosen.contains(source) { chosen.remove(source) } else { chosen.insert(source) }
  }

  public var canContinue: Bool { !chosen.isEmpty }

  /// Continue: the ticked sources not signed in yet, Telegram first (it is the quicker), then what they import.
  public func next() {
    guard step == .choose, canContinue else { return }
    clicks += 1
    queue = HistorySource.allCases.filter { chosen.contains($0) && !signedIn($0) }
    advance()
  }

  private func advance() {
    problem = nil
    watching?.cancel(); watching = nil
    guard !queue.isEmpty else { show(.importing); return }
    switch queue.removeFirst() {
    case .telegram:
      show(.telegram)
      startTelegram()
    case .whatsapp:
      let needsKey = connections["whatsapp"]?.needs.contains("WHATSAPP_DECRYPTION_KEY") ?? true
      prefill()
      show(needsKey ? .whatsappKey : .whatsappAccount)
    }
  }

  private func show(_ s: Step) { step = s; screens.append(s) }

  // MARK: Telegram

  /// The QR code (a sign-in under way is followed), and on to the next source once Telegram has signed in.
  private func startTelegram() {
    let running = connections.login("telegram").map { !$0.finished } ?? false
    watching = Task { [weak self] in
      guard let self else { return }
      if running { connections.follow("telegram") } else { _ = await connections.start("telegram") }
      await until("telegram")
    }
  }

  /// Start Again, after a failed sign-in (a wrong password, Telegram's flood wait).
  public func restartTelegram() {
    guard step == .telegram else { return }
    clicks += 1
    problem = nil
    startTelegram()
  }

  /// Open in Telegram: the login link, for Telegram on this Mac (the view opens it).
  public func openLink() -> URL? {
    guard step == .telegram, let link = connections.login("telegram")?.link else { return nil }
    clicks += 1
    return link
  }

  /// The cloud password, sent once and emptied.
  public func sendPassword(_ entry: SecretEntry) async {
    guard step == .telegram, !entry.value.isEmpty else { return }
    clicks += 1
    let p = entry.value
    entry.clear()
    let backend = connections.backend
    await connections.answer("telegram") { try await backend.sendTelegramPassword(p) }
  }

  /// Waits for [id]'s sign-in: done goes on to the next source; failed and cancelled stay for him to see.
  private func until(_ id: String) async {
    while !Task.isCancelled {
      if let l = connections.logins[id], l.finished {
        if l.state == .done {
          await connections.load()
          guard !Task.isCancelled else { return }
          advance()
        }
        return
      }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
  }

  // MARK: WhatsApp

  /// Paste: what the pasteboard had, as WhatsApp shows the key (groups of hex characters with spaces, dashes or line breaks).
  public func pasteKey(_ text: String?) async {
    guard step == .whatsappKey, !working else { return }
    clicks += 1
    await take(ConnectFormat.WhatsAppKey(text ?? ""))
  }

  /// The key typed into its field (Continue), the field emptied.
  public func typeKey(_ entry: SecretEntry) async {
    guard step == .whatsappKey, !working else { return }
    clicks += 1
    let k = ConnectFormat.WhatsAppKey(entry.value)
    entry.clear()
    await take(k)
  }

  private func take(_ k: ConnectFormat.WhatsAppKey) async {
    switch k {
    case .empty: problem = .nothingPasted
    case .characters(let n): problem = .characters(n)
    case .notAKey: problem = .notAKey
    case .key(let key): await setKey(key)
    }
  }

  /// The key through the signed Secrets change (this Mac's key, after Touch ID or the password); a Mac not set up
  /// for changes is set up first.
  private func setKey(_ key: String) async {
    problem = nil
    working = true
    defer { working = false }
    if secrets.overview == nil { await secrets.load() }
    if !secrets.enrolled, let code = demoSetUpCode { _ = await secrets.enroll(code: code, name: "Mac · demo", reason: "") }
    guard secrets.enrolled else { pendingKey = key; show(.setUpMac); return }
    let name = KeyNames.name(key: "WHATSAPP_DECRYPTION_KEY", label: secrets.overview?.key("WHATSAPP_DECRYPTION_KEY")?.label ?? "")
    switch await secrets.send(.setSecret("WHATSAPP_DECRYPTION_KEY", value: key, reason: String(localized: "set \(name)"))) {
    case .done:
      pendingKey = nil
      await connections.load()
      prefill()
      show(.whatsappAccount)
    case .cancelled:
      problem = .notConfirmed
    case .refused:
      if secrets.wantsEnrollment {
        secrets.wantsEnrollment = false
        pendingKey = key
        show(.setUpMac)
      } else {
        problem = .refused(secrets.status?.message ?? "")
      }
    }
  }

  /// Sets this Mac up with his authenticator's code, then sets the key he pasted.
  public func setUpMac(code: String, name: String) async {
    guard step == .setUpMac, !working else { return }
    clicks += 1
    problem = nil
    working = true
    let outcome = await secrets.enroll(code: code, name: name, reason: String(localized: "set up this Mac for changes to your secrets"))
    working = false
    guard outcome == .done, secrets.enrolled else {
      problem = outcome == .cancelled ? .notConfirmed : .refused(secrets.status?.message ?? "")
      return
    }
    if let k = pendingKey {
      pendingKey = nil
      step = .whatsappKey
      await setKey(k)
    }
  }

  /// The backup's Google account: a linked Google account's address, unless he typed one.
  private func prefill() {
    guard email.isEmpty else { return }
    let linked = (connections["whatsapp"]?.accounts ?? []) + (connections["google"]?.accounts ?? [])
    email = linked.first { ConnectFormat.validEmail($0.email) }?.email ?? ""
  }

  public var accountReady: Bool { ConnectFormat.validEmail(email) && ConnectFormat.numbers(numbers) != nil }

  /// Continue: the WhatsApp sign-in starts on the server (switching its module on first); its Google page follows.
  public func continueAccount() async {
    guard step == .whatsappAccount, !working, accountReady, let n = ConnectFormat.numbers(numbers) else { return }
    clicks += 1
    problem = nil
    working = true
    defer { working = false }
    guard await connections.start("whatsapp", ["email": email.trimmingCharacters(in: .whitespaces), "numbers": n]) != nil,
          let l = await connections.page("whatsapp"), !l.finished else { return }
    // Google's own page only, whatever the answer names.
    googlePage = l.url?.host() == "accounts.google.com" ? l.url : WhatsAppSignIn.setupURL
    show(.whatsappGoogle)
  }

  /// The `oauth_token` cookie Google set: to the server, once; on to the next source once it signed in.
  public func googleToken(_ token: String) {
    guard step == .whatsappGoogle, googlePage != nil else { return }
    googlePage = nil
    let backend = connections.backend
    watching?.cancel()
    watching = Task { [weak self] in
      guard let self else { return }
      await connections.answer("whatsapp") { try await backend.sendWhatsAppToken(token) }
      await until("whatsapp")
    }
  }

  /// Sign In Again, after Google's sign-in failed: back to the account (its fields kept); another phone's starts again.
  public func retryWhatsApp() {
    guard step == .whatsappGoogle else { return }
    clicks += 1
    connections.clearLogin("whatsapp")
    if phone != nil { Task { await signInPhone() } } else { show(.whatsappAccount) }
  }

  /// Another WhatsApp phone: the sign-in to the account it backs up to (the server knows which), then Google's page.
  /// A refusal (its backup key not set) is the connections model's error, shown on this step.
  public func signInPhone() async {
    guard let phone, !working else { return }
    if step != .whatsappGoogle { show(.whatsappGoogle) }
    googlePage = nil
    working = true
    defer { working = false }
    guard await connections.start("whatsapp", WhatsAppPhone.signInBody(number: phone)) != nil,
          let l = await connections.page("whatsapp"), !l.finished else { return }
    googlePage = l.url?.host() == "accounts.google.com" ? l.url : WhatsAppSignIn.setupURL
  }

  // MARK: closing

  /// The sheet closed: a sign-in still under way is cancelled on the server (the imports go on).
  public func close() {
    watching?.cancel(); watching = nil
    pendingKey = nil
    for s in HistorySource.allCases {
      connections.unfollow(s.rawValue)
      if (step == .telegram && s == .telegram) || (step == .whatsappGoogle && s == .whatsapp),
         let l = connections.login(s.rawValue), !l.finished {
        Task { await connections.cancel(s.rawValue) }
      }
    }
  }
}
