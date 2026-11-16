import CryptoKit
import LocalAuthentication
import Security
import SwiftUI
import SuslikKit

/// This Mac's key for Secrets & Payments: a P-256 key in the Secure Enclave that signs only right after Touch ID
/// (a fingerprint added later cannot use it). The host knows its public half once the owner enrolled it with his
/// authenticator code. The Enclave's wrapped key (useless off this Mac) is kept in the Keychain. The demo uses an
/// in-memory software key and no prompt.
@MainActor
enum MacKey {
  private static let service = "me.jagajaga.suslik.mac", account = "secure-key-v1"
  private static var demoKey: P256.Signing.PrivateKey?

  private static var demo: Bool { LaunchOptions.current.demo }

  /// The public key (SubjectPublicKeyInfo, base64), or nil before one is made.
  static var publicKey: String? {
    if demo { return demoKey?.publicKey.derRepresentation.base64EncodedString() }
    guard let blob = readBlob(), let k = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob) else { return nil }
    return k.publicKey.derRepresentation.base64EncodedString()
  }

  static var fingerprint: String? { publicKey.flatMap { SecureOps.fingerprint(keyB64: $0) } }

  /// The public key, made first when there is none.
  static func ensure() throws -> String {
    if let k = publicKey { return k }
    if demo { demoKey = P256.Signing.PrivateKey(); return publicKey! }
    guard SecureEnclave.isAvailable else { throw MacKeyError.noEnclave }
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                       [.privateKeyUsage, .biometryCurrentSet], &error) else { throw MacKeyError.noTouchID }
    let k = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
    writeBlob(k.dataRepresentation)
    return k.publicKey.derRepresentation.base64EncodedString()
  }

  static func forget() {
    demoKey = nil
    SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
  }

  /// Whether Touch ID can sign on this Mac now.
  static var canSign: Bool {
    demo || LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
  }

  /// Signs [payload] after Touch ID ([reason] is what the prompt says). DER, base64; nil when he cancelled.
  static func sign(_ payload: String, reason: String) async throws -> String? {
    let data = Data(payload.utf8)
    if demo {
      let k = demoKey ?? P256.Signing.PrivateKey()
      demoKey = k
      return try k.signature(for: data).derRepresentation.base64EncodedString()
    }
    guard let blob = readBlob() else { throw MacKeyError.notMade }
    let ctx = LAContext()
    ctx.localizedReason = reason
    return try await Task.detached {
      do {
        let k = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: ctx)
        return try k.signature(for: data).derRepresentation.base64EncodedString()
      } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel {
        return nil
      }
    }.value
  }

  private static func readBlob() -> Data? {
    var out: CFTypeRef?
    let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                              kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
    return out as? Data
  }

  private static func writeBlob(_ d: Data) {
    forget()
    SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecValueData: d,
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as CFDictionary, nil)
  }
}

enum MacKeyError: LocalizedError {
  case noEnclave, noTouchID, notMade
  var errorDescription: String? {
    switch self {
    case .noEnclave: String(localized: "This Mac has no Secure Enclave.")
    case .noTouchID: String(localized: "Set up Touch ID on this Mac first (System Settings ▸ Touch ID & Password).")
    case .notMade: String(localized: "Set up this Mac first.")
    }
  }
}

@MainActor @Observable
final class SecureModel {
  var view: JSONValue?
  var error: String?
  var busy = false
  /// The host's last answer, shown under the page.
  var answer: (ok: Bool, text: String)?
  let backend: Backend

  init(backend: Backend) { self.backend = backend }

  var enrolled: Bool { view.map { SecureOps.enrolled($0, fingerprint: MacKey.fingerprint) } ?? false }

  func load() async {
    do { view = try await backend.secureView(); error = nil } catch { self.error = (error as? GatewayError)?.message ?? error.localizedDescription }
  }

  /// One change: signed after Touch ID when it needs to be, sent, and the host's answer awaited (it takes a moment).
  func send(_ op: String, _ args: [String: Any], what: String) async -> Bool {
    busy = true
    defer { busy = false }
    do {
      let key = try MacKey.ensure()
      let id = SecureOps.newId()
      let payload = SecureOps.payload(id: id, op: op, args: args, ts: Int64(Date().timeIntervalSince1970 * 1000), nonce: SecureOps.newNonce())
      var sig: String?
      if SecureOps.needsSignature(op) {
        if op != "device.enroll" && !enrolled { answer = (false, String(localized: "Set up this Mac first, with your authenticator code.")); return false }
        guard MacKey.canSign else { throw MacKeyError.noTouchID }
        guard let s = try await MacKey.sign(payload, reason: what) else { return false }
        sig = s
      }
      var a = try await backend.secureSubmit(payload: payload, key: key, sig: sig)
      for _ in 0..<30 where !a.done {
        try await Task.sleep(nanoseconds: 1_500_000_000)
        a = try await backend.secureResult(id: id)
      }
      answer = a.done ? (a.ok, a.message) : (false, String(localized: "The server has not answered yet; look again in a minute."))
      await load()
      return a.done && a.ok
    } catch {
      answer = (false, (error as? GatewayError)?.message ?? error.localizedDescription)
      return false
    }
  }
}

// feature: settings.secrets
/// Settings ▸ Secrets & Payments (owner only): this Mac's key, the assistant's requests waiting for approval, payments
/// (on/off, card, limits, attempts), secrets and logins. Every change asks for Touch ID; the host checks it.
struct SecureSettings: View {
  let backend: Backend
  @State private var model: SecureModel
  @State private var settingUp = false
  @State private var code = ""
  @State private var editingSecret: String?
  @State private var secretValue = ""
  @State private var perPayment = ""
  @State private var monthly = ""
  @State private var confirm: (title: String, action: () -> Void)?

  init(backend: Backend) {
    self.backend = backend
    _model = State(initialValue: SecureModel(backend: backend))
  }

  var body: some View {
    Form {
      if let v = model.view {
        if v["available"]?.bool != true {
          Text("Secrets & payments are not set up on this server yet.").foregroundStyle(.secondary)
        } else {
          mac
          approvals(v)
          payments(v)
          secrets(v)
          logins(v)
        }
      } else {
        LoadStateRow(error: model.error)
      }
    }
    .formStyle(.grouped)
    .safeAreaInset(edge: .bottom) {
      if let a = model.answer {
        Label(a.text, systemImage: a.ok ? "checkmark.circle" : "exclamationmark.triangle")
          .foregroundStyle(a.ok ? Color.secondary : Color.red).font(.callout)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
          .background(.bar)
      }
    }
    .disabled(model.busy)
    .task { await model.load(); fillLimits() }
    .sheet(isPresented: $settingUp) { setUpSheet }
    .sheet(isPresented: Binding(get: { editingSecret != nil }, set: { if !$0 { editingSecret = nil } })) { secretSheet }
    .confirmationDialog(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
      Button(confirm?.title ?? "", role: .destructive) { confirm?.action() }
    }
  }

  @ViewBuilder private var mac: some View {
    Section {
      if model.enrolled {
        LabeledContent("This Mac") {
          HStack {
            Text("Can make changes").foregroundStyle(.secondary)
            Button("Forget…") {
              confirm = (String(localized: "Forget This Mac"), {
                guard let fp = MacKey.fingerprint else { return }
                Task { if await model.send("device.forget", ["device": fp], what: String(localized: "Forget this Mac")) { MacKey.forget() } }
              })
            }
          }
        }
      } else {
        LabeledContent("This Mac") { Button("Set Up This Mac…") { code = LaunchOptions.current.demo ? DemoSecure.code : ""; settingUp = true } }
      }
    } footer: {
      Text(model.enrolled ? "Every change asks for Touch ID, and your server checks that it was signed on this Mac."
                          : "Once, with the 6-digit code from your authenticator app. After that every change asks for Touch ID.")
        .font(.caption).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func approvals(_ v: JSONValue) -> some View {
    let pending = v["selfadmin"]?["pending"]?.array ?? []
    Section("Waiting for you") {
      if pending.isEmpty { Text("Nothing waiting").foregroundStyle(.secondary) }
      ForEach(Array(pending.enumerated()), id: \.offset) { _, p in
        VStack(alignment: .leading, spacing: 4) {
          Text(p["sentence"]?.string ?? "").fontWeight(.medium)
          if let r = p["reason"]?.string, !r.isEmpty { Text(r).font(.callout).foregroundStyle(.secondary) }
          HStack {
            if let e = p["expires"]?.number {
              let min = max(0, Int((e - Date().timeIntervalSince1970) / 60))
              Text(min >= 60 ? "\(min / 60) h left" : "\(min) min left").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            let args: [String: Any] = ["id": p["id"]?.string ?? "", "digest": p["digest"]?.string ?? ""]
            Button("Deny") { Task { _ = await model.send("approval.deny", args, what: "") } }
            Button("Approve") { Task { _ = await model.send("approval.approve", args, what: p["sentence"]?.string ?? "") } }
              .buttonStyle(.borderedProminent)
          }
        }
        .padding(.vertical, 2)
      }
    }
  }

  @ViewBuilder private func payments(_ v: JSONValue) -> some View {
    let pay = v["payments"] ?? .object([:])
    let limits = pay["limits"]
    let cur = limits?["currency"]?.string ?? "EUR"
    Section {
      Toggle("Payments", isOn: Binding(get: { pay["enabled"]?.bool == true }, set: { on in
        Task { _ = await model.send(on ? "pay.on" : "pay.off", [:], what: String(localized: "Turn payments on")) }
      }))
      if let card = pay["card"], card != .null {
        LabeledContent("Card") {
          HStack {
            Text("\(card["brand"]?.string ?? "Card") •••• \(card["last4"]?.string ?? "")  \(card["exp"]?.string ?? "")").monospacedDigit()
            Button("Delete…") {
              confirm = (String(localized: "Delete the Card"), { Task { _ = await model.send("card.delete", [:], what: String(localized: "Delete the payment card")) } })
            }
          }
        }
      } else {
        LabeledContent("Card", value: String(localized: "None (add one on your phone)"))
      }
      LabeledContent("Limits") {
        HStack(spacing: 6) {
          // Their names stand after them ("per payment", "a month"): in a form a field's own title is drawn before it,
          // inside the 80 points, in syllables ("Per pay-ment"), and the amount was cut (Looks run 43949826956,
          // 26-settings-secure).
          TextField("Per payment", text: $perPayment).labelsHidden().frame(width: 80).multilineTextAlignment(.trailing)
          Text("per payment").foregroundStyle(.secondary)
          TextField("A month", text: $monthly).labelsHidden().frame(width: 80).multilineTextAlignment(.trailing)
          Text("a month").foregroundStyle(.secondary)
          Button("Save") {
            Task { _ = await model.send("pay.limits", ["per_payment": perPayment, "monthly": monthly],
                                        what: String(localized: "Limits: \(perPayment) per payment, \(monthly) a month")) }
          }
          .disabled(perPayment == limits?["per_payment"]?.text && monthly == limits?["monthly"]?.text)
        }
      }
      LabeledContent("This month", value: "\(money(pay["spent"]?.number.map { String(format: "%.2f", $0) } ?? "0", cur)) / \(money(limits?["monthly"]?.text ?? "", cur))")
      ForEach(Array((pay["log"]?.array ?? []).prefix(5).enumerated()), id: \.offset) { _, e in
        HStack {
          Image(systemName: e["result"]?.string == "paid" ? "checkmark.circle" : e["result"]?.string == "refused" ? "xmark.circle" : "gearshape")
            .foregroundStyle(.secondary)
          Text(attempt(e)).lineLimit(1)
          Spacer()
          if let at = e["at"]?.number { Text(Date(timeIntervalSince1970: at).formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
        }
      }
    } header: {
      Text("Payments")
    } footer: {
      Text("Limits and on/off can also be changed in a chat, in your own words.").font(.caption).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func secrets(_ v: JSONValue) -> some View {
    Section("API keys") {
      ForEach(Array((v["secrets"]?.array ?? []).enumerated()), id: \.offset) { _, s in
        let key = s["key"]?.string ?? ""
        HStack {
          VStack(alignment: .leading, spacing: 1) {
            Text(key).font(.body.monospaced())
            Text(s["description"]?.string ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
          }
          Spacer()
          Text(s["set"]?.bool == true ? "Set" : "Not set").foregroundStyle(.secondary)
          Button(s["set"]?.bool == true ? "Change…" : "Set…") { secretValue = ""; editingSecret = key }
          if s["set"]?.bool == true && s["required"]?.bool != true {
            Button("Remove…") {
              confirm = (String(localized: "Remove \(key)"), { Task { _ = await model.send("secret.clear", ["key": key], what: String(localized: "Remove \(key)")) } })
            }
          }
        }
      }
    }
  }

  @ViewBuilder private func logins(_ v: JSONValue) -> some View {
    let google = v["google"]?.array ?? [], grants = v["grants"]?.array ?? []
    if !google.isEmpty || !grants.isEmpty {
      Section("Logins") {
        ForEach(Array(google.enumerated()), id: \.offset) { _, g in
          LabeledContent("Google · \(g["label"]?.string ?? "")") {
            HStack {
              Text(g["email"]?.string ?? "").foregroundStyle(.secondary)
              Button("Unlink…") {
                let email = g["email"]?.string ?? ""
                confirm = (String(localized: "Unlink \(email)"), {
                  Task { _ = await model.send("google.unlink", ["label": g["label"]?.string ?? ""], what: String(localized: "Unlink \(email)")) }
                })
              }
            }
          }
        }
        ForEach(Array(grants.enumerated()), id: \.offset) { _, g in
          LabeledContent(g["kind"]?.string ?? "") {
            HStack {
              Text("Used \(Int(g["uses"]?.number ?? 0)) times").foregroundStyle(.secondary)
              Button("Remove…") {
                confirm = (String(localized: "Remove a Permission"), {
                  Task { _ = await model.send("grant.revoke", ["grant": g["id"]?.string ?? ""], what: String(localized: "Remove a permission")) }
                })
              }
            }
          }
        }
      }
    }
  }

  private var setUpSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Set Up This Mac").font(.headline)
      Text("The 6-digit code from your authenticator app proves it is you. This Mac then makes its own key, kept in its Secure Enclave behind Touch ID.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      TextField("Authenticator code", text: $code).textFieldStyle(.roundedBorder).font(.title3.monospacedDigit())
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { settingUp = false }.keyboardShortcut(.cancelAction)
        Button("Set Up") {
          let c = code.replacingOccurrences(of: " ", with: "")
          settingUp = false
          Task {
            _ = await model.send("device.enroll", ["code": c, "name": "Mac · " + (Host.current().localizedName ?? DiagnosticsReporter.macModel)],
                                 what: String(localized: "Let this Mac make changes"))
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(code.replacingOccurrences(of: " ", with: "").range(of: #"^\d{6}$"#, options: .regularExpression) == nil)
      }
    }
    .padding(20).frame(width: 380)
  }

  private var secretSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(editingSecret ?? "").font(.headline.monospaced())
      Text("The value is never shown again. The assistant restarts with it in a minute.").foregroundStyle(.secondary)
      SecureField("Value", text: $secretValue).textFieldStyle(.roundedBorder)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { editingSecret = nil }.keyboardShortcut(.cancelAction)
        Button("Save") {
          let key = editingSecret ?? "", value = secretValue
          editingSecret = nil; secretValue = ""
          Task { _ = await model.send("secret.set", ["key": key, "value": value], what: String(localized: "Set \(key)")) }
        }
        .keyboardShortcut(.defaultAction).disabled(secretValue.isEmpty)
      }
    }
    .padding(20).frame(width: 380)
  }

  private func fillLimits() {
    let l = model.view?["payments"]?["limits"]
    perPayment = l?["per_payment"]?.text ?? ""
    monthly = l?["monthly"]?.text ?? ""
  }

  private func money(_ amount: String, _ cur: String) -> String {
    guard let n = Double(amount) else { return amount }
    return n.formatted(.currency(code: cur))
  }

  private func attempt(_ e: JSONValue) -> String {
    let amount = e["amount"]?.text.map { money($0, e["currency"]?.string ?? "EUR") } ?? ""
    let site = (e["site"]?.string ?? "").replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
    let parts = [amount, site].filter { !$0.isEmpty }
    return parts.isEmpty ? (e["event"]?.string ?? "") : parts.joined(separator: " · ")
  }
}

private struct LoadStateRow: View {
  let error: String?
  var body: some View {
    if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
    else { HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) } }
  }
}
