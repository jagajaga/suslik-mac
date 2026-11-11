import SwiftUI
import SuslikKit

// feature: auth.sign_in
/// Sign in with the same account as the phone: server, user name, password and the authenticator code.
struct LoginView: View {
  @Bindable var model: AppModel
  /// The build's gateway (SUSLIK_SERVER, baked into Info.plist by scripts/bundle.sh); empty in a plain `swift run`.
  @State private var server = Bundle.main.object(forInfoDictionaryKey: "SuslikServer") as? String ?? ""
  @State private var username = ""
  @State private var password = ""
  @State private var totp = ""
  @FocusState private var focus: Field?
  enum Field { case user, password, code }

  var body: some View {
    VStack {
      VStack(spacing: 18) {
        Text("🐹").font(.system(size: 56))
        Text("Suslik").font(.largeTitle.weight(.semibold))
        Text("Sign in with the same account as on your phone.").foregroundStyle(.secondary)
        VStack(spacing: 10) {
          TextField("User name", text: $username).focused($focus, equals: .user)
          SecureField("Password", text: $password).focused($focus, equals: .password)
          TextField("Authenticator code", text: $totp).focused($focus, equals: .code)
            .onSubmit { submit() }
        }
        .textFieldStyle(.roundedBorder)
        .frame(width: 300)
        DisclosureGroup("Server") {
          TextField("Server", text: $server, prompt: Text(verbatim: "https://suslik.example.com")).textFieldStyle(.roundedBorder)
        }
        .frame(width: 300)
        if let error = model.error {
          Text(error).foregroundStyle(.red).font(.callout).multilineTextAlignment(.center).frame(width: 300)
        }
        Button(action: submit) {
          if model.signingIn { ProgressView().controlSize(.small) } else { Text("Sign In").frame(width: 120) }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .disabled(model.signingIn || username.isEmpty || password.isEmpty || totp.count < 6)
      }
      .padding(40)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { focus = .user }
  }

  private func submit() {
    Task { await model.signIn(server: server, username: username, password: password, totp: totp) }
  }
}
