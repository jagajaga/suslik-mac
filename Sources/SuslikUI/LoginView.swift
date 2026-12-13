import SwiftUI
import SuslikKit

// feature: auth.sign_in
/// What the sign-in screen and the pairing question need from the app's session model (the Mac's AppModel, the
/// iPhone's PhoneModel): both apps sign in, and ask before a pairing link signs them in, the same way.
@MainActor public protocol SignInModel: AnyObject, Observable {
  var signingIn: Bool { get }
  var error: String? { get set }
  /// A pairing link waiting for the user's yes (feature: auth.pair).
  var pendingPair: PairLink? { get set }
  /// The server of the session open now, if any (the one a pairing would leave).
  var currentServer: String? { get }
  func signIn(server: String, username: String, password: String, totp: String) async
  /// Any route's pairing link: ask first, never pair on arrival.
  func receive(_ link: PairLink)
  func confirmPair() async
  /// "Try the Demo" (feature: auth.sign_in): the in-process demo server, with nothing kept on disk and no session saved.
  func openDemo()
}

/// Sign in with the same account as the phone: server, user name, password and the authenticator code. A pairing
/// link pasted into the server field signs in with it instead (after the question). "Try the Demo" below opens the
/// demo inside the app. [footer]: the app's own way in below them (the Mac's "Run Suslik on This Mac…").
public struct LoginView<Model: SignInModel, Footer: View>: View {
  @Bindable var model: Model
  let footer: Footer
  /// The server last signed in to; empty on a fresh install (the app has no default server).
  @State private var server = SessionStore.lastServer ?? ""
  @State private var username = ""
  @State private var password = ""
  @State private var totp = ""
  @FocusState private var focus: Field?
  enum Field { case server, user, password, code }

  public init(model: Model, @ViewBuilder footer: () -> Footer) {
    self.model = model; self.footer = footer()
  }

  /// The form's width: the Mac's 300 pt column; on a phone up to that, inside its margins.
  static var formWidth: CGFloat { 300 }

  #if os(macOS)
  static var margins: EdgeInsets { EdgeInsets(top: 40, leading: 40, bottom: 40, trailing: 40) }
  static var blurb: String { String(localized: "Sign in with the same account as on your phone.") }
  #else
  static var margins: EdgeInsets { EdgeInsets(top: 40, leading: 24, bottom: 40, trailing: 24) }
  static var blurb: String { String(localized: "Sign in with the same account as on your Mac or Android phone.") }
  #endif

  public var body: some View {
    PhoneScroll {
      VStack(spacing: 18) {
        BrandMark(size: 84)
        Text(verbatim: AppIdentity.current.name).font(.largeTitle.weight(.semibold))
        Text(Self.blurb).foregroundStyle(.secondary).multilineTextAlignment(.center)
        VStack(spacing: 10) {
          TextField("Server", text: $server, prompt: Text("Server")).focused($focus, equals: .server)
            .textContentType(.URL).autocorrectionDisabled().urlField()
          if pasted == nil {
            TextField("User name", text: $username).focused($focus, equals: .user).textContentType(.username).plainField()
            SecureField("Password", text: $password).focused($focus, equals: .password).textContentType(.password)
            TextField("Authenticator code", text: $totp).focused($focus, equals: .code).textContentType(.oneTimeCode).codeField()
              .onSubmit { submit() }
          }
        }
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: Self.formWidth)
        if let error = model.error {
          Text(error).foregroundStyle(.red).font(.callout).multilineTextAlignment(.center).frame(maxWidth: Self.formWidth)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let link = pasted {
          // A pasted setup link (feature: auth.pair): the sheet asks before anything is sent.
          Button("Sign In with This Link") { model.receive(link) }
            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        } else {
          Button(action: submit) {
            if model.signingIn { ProgressView().controlSize(.small) } else { Text("Sign In").frame(width: 120) }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .keyboardShortcut(.defaultAction)
          .disabled(model.signingIn || ServerAddress.normalize(server) == nil || username.isEmpty || password.isEmpty || totp.count < 6)
        }
        // feature: auth.sign_in
        // Apple's reviewers and the curious: everything on the demo server inside the app, no account needed. As wide
        // as Sign In above it.
        Button { model.openDemo() } label: { Text("Try the Demo").frame(width: 120) }
          .buttonStyle(.bordered).controlSize(.large)
          .disabled(model.signingIn)
        footer
      }
      .padding(Self.margins)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // The Mac starts typing in the first empty field; the iPhone waits for a tap (a keyboard over half the screen
    // before he has read it).
    #if os(macOS)
    .onAppear { focus = server.isEmpty ? .server : .user }
    #endif
  }

  private var pasted: PairLink? { PairLink(string: server) }

  private func submit() {
    guard let server = ServerAddress.normalize(server) else { return }
    Task { await model.signIn(server: server, username: username, password: password, totp: totp) }
  }
}

public extension LoginView where Footer == EmptyView {
  init(model: Model) { self.init(model: model) { EmptyView() } }
}
