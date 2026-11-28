import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: setup.local_mac

/// What the done screen does besides drawing: the phone's code (and a new one when it runs out), this Mac signing
/// itself in with the setup's own code, and the owner saving the sign-in details. What must outlive the window (saved,
/// signed in once) is kept by LocalSetup, so opening the window again does not show or do it again.
@MainActor @Observable
final class SetupDoneState {
  let result: SetupResult
  private(set) var code: String
  private(set) var expires: Date
  private(set) var minting = false
  private(set) var mintError: String?
  private(set) var signInError: String?
  /// The server this Mac is signed in to when it is not this one: it is not left without the user's yes.
  private(set) var leaving: String?
  @ObservationIgnored let model: AppModel
  @ObservationIgnored let setup: LocalSetup
  @ObservationIgnored let now: () -> Date
  @ObservationIgnored private let mint: @MainActor () async throws -> PairCode

  init(result: SetupResult, model: AppModel, setup: LocalSetup, now: @escaping () -> Date = Date.init,
       mint: (@MainActor () async throws -> PairCode)? = nil) {
    self.result = result; self.model = model; self.setup = setup; self.now = now
    code = result.pairCode; expires = result.pairExpires
    self.mint = mint ?? { [unowned model] in
      // This Mac's own session mints the code.
      guard let s = model.store?.session else { throw GatewayError(status: 401, message: SetupDoneState.notSignedIn) }
      return try await GatewayClient(server: s.server, token: s.token).mintPairCode()
    }
  }

  static var notSignedIn: String { String(localized: "This Mac is not signed in to Suslik yet.") }
  /// Signed in, but to another server: its session cannot mint a code for this one.
  static func signedInElsewhere(_ host: String) -> String {
    String(localized: "This Mac is signed in to another server. Sign in to \(host) first to show a new code.")
  }

  /// Why this Mac cannot show a new code for this server: not signed in at all, or signed in to another one.
  var cannotMint: String {
    guard model.store != nil else { return Self.notSignedIn }
    return Self.signedInElsewhere(PairLink(server: result.serverURL, code: code)?.host ?? result.serverURL)
  }

  var link: PairLink? { PairLink(server: result.serverURL, code: code) }
  var expired: Bool { now() >= expires }
  /// "I saved these" was pressed in this session.
  var saved: Bool { setup.resultSaved }
  /// This Mac's session is on the server that was just set up.
  var signedInHere: Bool {
    guard let s = model.store?.session else { return false }
    return ServerAddress.normalize(s.server) == ServerAddress.normalize(result.serverURL)
  }

  /// "I saved these": forgets the kept copy and folds the sign-in details away.
  func confirmSaved() { setup.confirmSaved() }

  /// A new code for the phone, minted by this Mac's session on this server; signed in anywhere else, it says so.
  func newCode() async {
    guard !minting else { return }
    guard signedInHere else { mintError = cannotMint; return }
    minting = true; mintError = nil
    defer { minting = false }
    do {
      let fresh = try await mint()
      code = fresh.code; expires = fresh.expires
    } catch {
      mintError = (error as? GatewayError)?.message ?? error.localizedDescription
    }
  }

  /// The setup's own code signs this Mac in without the confirmation sheet, once per session: the user already said
  /// yes by running the setup. Nothing happens when this Mac is already signed in to this server. Signed in to another
  /// one, it waits for [confirmed] (the button that names the server being left).
  func signInSelf(confirmed: Bool = false) async {
    guard let link = PairLink(server: result.serverURL, code: result.pairCode) else { return }
    if let s = model.store?.session {
      if ServerAddress.normalize(s.server) == link.server { leaving = nil; return }
      if !confirmed { leaving = s.server; return }
    }
    if !confirmed { guard setup.claimSelfSignIn() else { return } }
    signInError = nil
    // The done screen offers "Connect your sources" itself (SourcesFirstRun), not the main window.
    await model.pair(with: link, offerSources: false)
    if signedInHere { leaving = nil } else { signInError = model.error ?? String(localized: "Something went wrong.") }
  }
}

/// The last screen of "Run Suslik on This Mac": where Suslik is, how to get back in, and the phone's QR code.
struct SetupDoneView: View {
  let result: SetupResult
  @Bindable var model: AppModel
  let setup: LocalSetup
  /// The start-at-login and keep-awake choices; nil where there is no lifecycle (previews, most tests).
  var lifecycle: LocalLifecycle?
  @State private var state: SetupDoneState

  init(result: SetupResult, model: AppModel, setup: LocalSetup, lifecycle: LocalLifecycle? = nil, state: SetupDoneState? = nil) {
    self.result = result; self.model = model; self.setup = setup; self.lifecycle = lifecycle
    _state = State(initialValue: state ?? SetupDoneState(result: result, model: model, setup: setup))
  }

  private static let apk = URL(string: "https://github.com/jagajaga/suslik-android/releases/latest/download/suslik.apk")!
  /// The phone card's two buttons are the same size.
  private static let buttonWidth: CGFloat = 150

  var body: some View {
    SetupScreen {
      VStack(alignment: .leading, spacing: 4) {
        Text("Suslik is running on this Mac").font(.title2.weight(.semibold))
        Text(result.serverURL).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
      }
      if let old = state.leaving, let link = PairLink(server: result.serverURL, code: result.pairCode) { leave(old, link) }
      if let failed = state.signInError {
        SetupNotice(kind: .warning, text: String(localized: "This Mac could not sign itself in: \(failed) Sign in with the owner details instead."))
      }
      if !state.saved { owner }
      phone
      // feature: connect.list
      // The optional "Connect your sources" (Google, Telegram, WhatsApp, more), once this Mac is signed in to the server it
      // set up (the owner's account).
      if state.signedInHere, let backend = model.store?.backend { SourcesFirstRun(backend: backend, server: result.serverURL) }
      SetupCard(title: String(localized: "Get the Android app")) {
        Text("Open this link on your Android phone to install Suslik.").fixedSize(horizontal: false, vertical: true)
        Link("suslik.apk", destination: Self.apk)
      }
      if !result.graphOn {
        SetupNotice(kind: .info, text: String(localized: "The knowledge graph is off. Suslik answers without it; see Settings ▸ Secrets."))
          .setupFrame("graph-off")
      }
      SetupNotice(kind: .info, text: SetupText.stayOn())
      stayOnToggles
    } footer: { EmptyView() }
    .task { await state.signInSelf() }
    .task { await lifecycle?.launch() }
  }

  /// Signed in to another server: say which one is left, and sign in only when asked.
  private func leave(_ old: String, _ link: PairLink) -> some View {
    SetupCard(title: String(localized: "This Mac is signed in to another server")) {
      Text(String(localized: "Sign this Mac in to the Suslik you just set up when you are ready.") + " " + PairWords.leaving(old))
        .fixedSize(horizontal: false, vertical: true)
      Button(String(localized: "Sign In to \(link.host)")) { Task { await state.signInSelf(confirmed: true) } }
        .disabled(model.signingIn)
    }
    .setupFrame("leave-server")
  }

  @ViewBuilder private var stayOnToggles: some View {
    if let lifecycle {
      SetupCard(title: String(localized: "Keep Suslik running")) { LocalStayOnToggles(lifecycle: lifecycle) }
        .setupFrame("stay-on")
    }
  }

  private var owner: some View {
    SetupCard(title: String(localized: "Your owner sign-in")) {
      Text("Save these now. They are shown only once and are how you get back in if you lose your devices.")
        .fixedSize(horizontal: false, vertical: true)
      if setup.resultNotKept {
        SetupNotice(kind: .warning, text: String(localized: "These could not be kept on this Mac; save them now."))
          .setupFrame("not-kept")
      }
      // The checkbox ends the left column, beside the code rather than under it: under it, the code's height left an
      // empty band between the details and the checkbox.
      HStack(alignment: .top, spacing: 20) {
        VStack(alignment: .leading, spacing: 12) {
          field(String(localized: "User name"), result.owner.username, secret: false)
          field(String(localized: "Password"), result.owner.password, secret: true)
          Text("Scan the code with an authenticator app, and enter the 6 digits it shows when you sign in.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          Toggle("I saved these", isOn: Binding(get: { state.saved }, set: { if $0 { state.confirmSaved() } }))
            .toggleStyle(.checkbox)
            .setupFrame("saved-toggle")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        PairQR(text: result.owner.totpURI, points: 180, frameName: "totp-qr", label: String(localized: "QR code for your authenticator app"))
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .setupFrame("owner-signin")
  }

  static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

  /// What Copy puts on the pasteboard: the text, and for a [secret] the concealed marker (nspasteboard.org), so
  /// clipboard managers do not keep it.
  static func pasteboardItems(_ value: String, secret: Bool) -> [(NSPasteboard.PasteboardType, String)] {
    secret ? [(.string, value), (concealed, "")] : [(.string, value)]
  }

  static func copy(_ value: String, secret: Bool, to pb: NSPasteboard = .general) {
    let items = pasteboardItems(value, secret: secret)
    pb.clearContents()
    pb.declareTypes(items.map(\.0), owner: nil)
    for (type, text) in items { pb.setString(text, forType: type) }
  }

  private func field(_ label: String, _ value: String, secret: Bool) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      HStack(spacing: 8) {
        Text(value).font(.body.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        Button("Copy") { Self.copy(value, secret: secret) }
          .controlSize(.small)
          .accessibilityLabel(Text(String(localized: "Copy") + " " + label))
      }
    }
  }

  private var phone: some View {
    SetupCard(title: String(localized: "Connect your phone")) {
      // Above the code, the card's full width: beside a 230-point code it would break before its last words.
      Text("Scan with your phone's camera, then tap Open in Suslik").fixedSize(horizontal: false, vertical: true)
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        let expired = state.expired
        // Centred on the code: its white quiet zone would leave top-aligned words floating above the modules.
        HStack(alignment: .center, spacing: 20) {
          if let link = state.link { PairQR(link: link, points: 230, expired: expired) }
          VStack(alignment: .leading, spacing: 10) {
            if expired { expiredCode } else { liveCode }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  private var liveCode: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("This code works until \(state.expires.formatted(date: .omitted, time: .shortened)).")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if let link = state.link {
        Button { NSWorkspace.shared.open(link.url) } label: { Text("Open in Suslik").frame(minWidth: Self.buttonWidth) }
          .setupFrame("open-in-suslik")
      }
    }
  }

  private var expiredCode: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("This code has expired.").font(.callout).foregroundStyle(.secondary)
      Button { Task { await state.newCode() } } label: {
        Group { if state.minting { ProgressView().controlSize(.small) } else { Text("Show a New Code") } }
          .frame(minWidth: Self.buttonWidth)
      }
      .disabled(state.minting)
      .setupFrame("new-code")
      if let e = state.mintError { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
    }
  }
}

// feature: connect.list
/// The step as a card at the end of "Run Suslik on This Mac", once this Mac is signed in to the server it set up; it
/// counts as offered there, so the main window does not offer it again.
struct SourcesFirstRun: View {
  @State private var model: ConnectionsModel
  let server: String
  private let polls: Bool

  /// Drawn at once from the last list kept for [server], else from the catalog this app ships; hidden when the server
  /// says it has no Connections (or not for him).
  init(backend: SectionsBackend, server: String) {
    _model = State(initialValue: ConnectionsModel(backend: backend, cache: ConnectCache(server: server), bundled: true))
    self.server = server; polls = true
  }

  /// For pictures and tests: a model already loaded.
  init(model: ConnectionsModel, server: String) {
    _model = State(initialValue: model)
    self.server = server; polls = false
  }

  var body: some View {
    Group {
      if model.list != nil, !model.unavailable {
        SetupCard(title: String(localized: "Connect your sources")) {
          Text("Optional. You can connect any of these later in Settings ▸ Connections.").foregroundStyle(SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe("setup card subtitle")
          ConnectSources(model: model, server: server)
            .environment(\.openSecret) { SettingsRouter.shared.openSecret($0); SettingsRouter.shared.open(page: nil) }
            .environment(\.openLocalTools) { SettingsRouter.shared.open(page: "tools") }
            .environment(\.askSuslik) { SharedIn.post(files: [], text: $0) }
        }
        .setupFrame("connect-sources")
        // Offered once the server answered (the main window does not offer it again).
        .onChange(of: model.source == .server, initial: true) { _, answered in if answered { SourcesStepMemory().markOffered(server) } }
      }
    }
    .task(id: model.round) { if polls { await model.poll() } }
    .onDisappear { if polls { model.stop() } }
  }
}
