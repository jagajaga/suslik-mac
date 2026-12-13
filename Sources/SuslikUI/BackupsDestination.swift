import SwiftUI
import SuslikKit

// feature: settings.backups, settings.backups.destination
/// Change where backups go (Set up backups when there is no place yet): the one form of the Mac and the iPhone, opened
/// from Settings ▸ Backups. A choice of three storages, where to make the keys (with a link to that page) and what it
/// costs, the fields, then Check and save: the signed change `backup.destination` (BackupDestinationFlow, SuslikKit),
/// with the secret key beside it, emptied as it is sent. The server checks the bucket (it writes, reads and deletes a
/// test file) before it changes anything, and its answer is shown as it gives it.
///
/// Built from the shared pieces of the Backups and Secrets sheets (SecretsSheet, SecretsBadge, MacSetUpStep).
public struct BackupDestinationPanel: View {
  @State private var flow: BackupDestinationFlow
  @State private var code = ""
  let close: () -> Void

  public init(backend: SectionsBackend, demo: Bool, first: Bool, close: @escaping () -> Void) {
    let changes = ConnectorChanges(secrets: SecretsModel(backend: backend, signer: demo ? DemoSigner.shared : MacKeySigner()),
                                   demoSetUpCode: demo ? DemoSecrets.code : nil)
    _flow = State(initialValue: BackupDestinationFlow(first: first, changes: changes))
    self.close = close
  }

  /// For pictures and tests: a form already filled in.
  init(flow: BackupDestinationFlow, close: @escaping () -> Void = {}) {
    _flow = State(initialValue: flow)
    self.close = close
  }

  public var body: some View {
    SecretsSheet(title: flow.title, width: 540,
                 action: flow.done != nil ? nil : flow.settingUp ? String(localized: "Set Up") : String(localized: "Check and save"),
                 canAct: flow.settingUp ? code.filter(\.isNumber).count == 6 && !flow.working : flow.canSend,
                 act: flow.settingUp ? setUp : send, close: finish, actionBelow: true) {
      if let done = flow.done {
        SecretsBadge(text: done, tone: .good, probe: "destination done", wraps: true)
      } else if flow.settingUp {
        MacSetUpStep(intro: Self.setUpIntro, code: $code, working: flow.working, problem: flow.problem)
      } else {
        form
      }
    }
    // The secret key (and a change waiting for this device to be set up) does not outlive the form.
    .onDisappear { flow.close(); code = "" }
  }

  @ViewBuilder private var form: some View {
    @Bindable var flow = flow
    @Bindable var secret = flow.secret
    #if os(macOS)
    Picker("Storage", selection: $flow.storage) {
      ForEach(BackupStorage.allCases) { s in Text(s.title).tag(s) }
    }
    .labelsHidden().pickerStyle(.radioGroup).disabled(flow.working)
    #else
    // The iPhone: a menu, as its location's (an inline picker outside a list is a wheel).
    menuRow(String(localized: "Storage"), $flow.storage, BackupStorage.allCases.map { ($0, $0.title) }).disabled(flow.working)
    #endif
    if let help = flow.storage.help {
      Text(help).fixedSize(horizontal: false, vertical: true).contrastProbe("destination help")
    }
    if let url = flow.storage.link, let title = flow.storage.linkTitle {
      Button { Platform.open(url) } label: { Label(title, systemImage: "arrow.up.right.square") }
    }
    if let price = flow.storage.price {
      Text(price).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("destination price")
    }
    fields {
      switch flow.storage {
      case .hetzner:
        menuRow(String(localized: "Location"), $flow.hetznerPlace, flow.storage.places.map { ($0.code, $0.label) })
      case .digitalocean:
        menuRow(String(localized: "Region"), $flow.spacesPlace, flow.storage.places.map { ($0.code, $0.label) })
      case .other:
        fieldRow(String(localized: "Endpoint"), hint: flow.endpointHint) {
          TextField("Endpoint", text: $flow.endpoint, prompt: Text(verbatim: "s3.example.com")).labelsHidden().plainEntry(url: true)
        }
      }
      if flow.storage != .other {
        #if os(macOS)
        GridRow {
          Text(verbatim: "")
          Toggle("Use a bucket I already have", isOn: $flow.ownBucket).toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading)
        }
        #else
        Toggle("Use a bucket I already have", isOn: $flow.ownBucket)
        #endif
      }
      if flow.asksBucket {
        fieldRow(String(localized: "Bucket"), hint: flow.bucketHint) {
          TextField("Bucket", text: $flow.bucket, prompt: Text(verbatim: "suslik-backups")).labelsHidden().plainEntry()
        }
      }
      fieldRow(String(localized: "Access key"), hint: flow.accessKeyHint) {
        TextField("Access key", text: $flow.accessKey, prompt: Text(verbatim: "")).labelsHidden().plainEntry()
      }
      fieldRow(String(localized: "Secret key"), hint: flow.secretHint) {
        SecureField("Secret key", text: $secret.value, prompt: Text(verbatim: "")).labelsHidden().plainEntry()
      }
    }
    .disabled(flow.working)
    Text("Your backup key stays the same. Backups already made stay where they are.")
      .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("destination note")
    if flow.working {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        ProgressView().controlSize(.small)
        Text("Checking: Suslik writes, reads and deletes a test file in the bucket…").foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true)
      }
      .font(.callout)
    } else if let p = flow.problem {
      Text(p).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .contrastProbe("destination problem")
    }
  }

  /// The fields: a form grid on the Mac (titles on the left), titles above them on the iPhone's narrow sheet.
  @ViewBuilder private func fields(@ViewBuilder _ rows: () -> some View) -> some View {
    #if os(macOS)
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) { rows() }
      .frame(maxWidth: .infinity, alignment: .leading)
    #else
    VStack(alignment: .leading, spacing: 14) { rows() }
    #endif
  }

  /// A choice from a short list, as a pop-up menu.
  private func menuRow<V: Hashable>(_ title: String, _ selection: Binding<V>, _ choices: [(V, String)]) -> some View {
    let picker = Picker(title, selection: selection) {
      ForEach(choices, id: \.0) { c in Text(verbatim: c.1).tag(c.0) }
    }
    #if os(macOS)
    return GridRow {
      Text(title).gridColumnAlignment(.trailing)
      picker.labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
    }
    #else
    // Its title above it, as the fields' ("Another S3-compatible storage" left no room for "Storage" beside it), and its
    // choice in line with them (a menu picker's own button is inset from the left).
    return VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.callout).foregroundStyle(SecretsBadge.quietText)
      Menu {
        picker
      } label: {
        HStack(spacing: 4) {
          Text(verbatim: choices.first { $0.0 == selection.wrappedValue }?.1 ?? "")
          Image(systemName: "chevron.up.chevron.down").imageScale(.small)
        }
      }
    }
    #endif
  }

  @ViewBuilder private func fieldRow(_ title: String, hint: String?, @ViewBuilder field: () -> some View) -> some View {
    #if os(macOS)
    GridRow {
      Text(title).gridColumnAlignment(.trailing)
      field().frame(maxWidth: .infinity)
    }
    if let hint {
      GridRow {
        Text(verbatim: "")
        Text(hint).font(.caption).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true)
      }
    }
    #else
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.callout).foregroundStyle(SecretsBadge.quietText)
      field()
      if let hint { Text(hint).font(.caption).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true) }
    }
    #endif
  }

  static var setUpIntro: String {
    #if os(macOS)
    String(localized: "Changing where backups go needs a Mac you set up. Set this one up once: type the 6-digit code from your authenticator app.")
    #else
    String(localized: "Changing where backups go needs an iPhone you set up. Set this one up once: type the 6-digit code from your authenticator app.")
    #endif
  }

  private func send() { Task { await flow.send() } }

  private func setUp() {
    let c = code.filter(\.isNumber)
    code = ""
    Task { await flow.setUp(code: c, name: Platform.deviceName) }
  }

  private func finish() {
    flow.close()
    close()
  }
}

private extension View {
  /// A field for a name, a host or a key: as typed, no corrections.
  func plainEntry(url: Bool = false) -> some View {
    textFieldStyle(.roundedBorder).textContentType(nil).autocorrectionDisabled()
      #if os(iOS)
      .textInputAutocapitalization(.never)
      .keyboardType(url ? .URL : .asciiCapable)
      #endif
  }
}
