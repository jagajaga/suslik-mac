import SwiftUI
import SuslikKit

// feature: auth.sign_in
/// Sign in with the same account as the phone: server, user name, password and the authenticator code.
struct LoginView: View {
  @Environment(\.openWindow) private var openWindow
  @Bindable var model: AppModel
  /// The server last signed in to; empty on a fresh install (the app has no default server).
  @State private var server = SessionStore.lastServer ?? ""
  @State private var username = ""
  @State private var password = ""
  @State private var totp = ""
  @FocusState private var focus: Field?
  enum Field { case server, user, password, code }

  var body: some View {
    VStack {
      VStack(spacing: 18) {
        Text("🐹").font(.system(size: 56))
        Text("Suslik").font(.largeTitle.weight(.semibold))
        Text("Sign in with the same account as on your phone.").foregroundStyle(.secondary)
        VStack(spacing: 10) {
          TextField("Server", text: $server, prompt: Text("Server")).focused($focus, equals: .server)
            .textContentType(.URL).autocorrectionDisabled()
          if pasted == nil {
            TextField("User name", text: $username).focused($focus, equals: .user)
            SecureField("Password", text: $password).focused($focus, equals: .password)
            TextField("Authenticator code", text: $totp).focused($focus, equals: .code)
              .onSubmit { submit() }
          }
        }
        .textFieldStyle(.roundedBorder)
        .frame(width: 300)
        if let error = model.error {
          Text(error).foregroundStyle(.red).font(.callout).multilineTextAlignment(.center).frame(width: 300)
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
        // feature: setup.local_mac
        Button("Run Suslik on This Mac…") { openWindow(id: "setup") }
          .buttonStyle(.link)
      }
      .padding(40)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { focus = server.isEmpty ? .server : .user }
  }

  private var pasted: PairLink? { PairLink(string: server) }

  private func submit() {
    guard let server = ServerAddress.normalize(server) else { return }
    Task { await model.signIn(server: server, username: username, password: password, totp: totp) }
  }
}
