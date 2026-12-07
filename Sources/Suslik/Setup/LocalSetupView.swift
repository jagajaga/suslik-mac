import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: setup.local_mac

/// The one LocalSetup of the app (the setup window, Settings and the lifecycle share it).
@MainActor enum LocalMacSetup {
  private static let parts = make()
  static var shared: LocalSetup { parts.setup }
  static var vm: LocalVM { parts.vm }
  static var store: LocalSetupStore { parts.store }

  static func make() -> (setup: LocalSetup, vm: LocalVM, store: LocalSetupStore) {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik", isDirectory: true)
    let runner = ProcessRunner()
    // The VM's state under ~/.suslik: its socket paths must stay under macOS's 104 bytes (Runtime.vmHome).
    let runtime = Runtime(root: support.appendingPathComponent("runtime", isDirectory: true), runner: runner, downloader: URLSessionDownloader(),
                          vmHome: Runtime.vmHome(home: NSHomeDirectory()), colimaCache: Runtime.colimaCache(home: NSHomeDirectory()))
    let vm = LocalVM(runtime: runtime, runner: runner)
    let store = LocalSetupStore(dir: support)
    return (LocalSetup(runtime: runtime, vm: vm, funnel: Funnel(vm: vm), status: { SetupStatusClient(publicName: $0, code: $1) },
                       store: store, demo: LaunchOptions.current.demo, openURL: { Platform.open($0) }), vm, store)
  }
}

/// "Run Suslik on This Mac": intro, the machine check and its consent, the answers, then the progress.
struct LocalSetupView: View {
  @Bindable var setup: LocalSetup
  @Bindable var model: AppModel
  @State private var answers = SetupAnswers(ownerName: SetupText.firstName())
  @State private var consented = false
  @State private var confirmRemove = false
  @State private var removeError: String?

  var body: some View {
    Group {
      switch setup.phase {
      case .idle:
        if setup.installed { SetupInstalledView(lifecycle: LocalLifecycle.shared) }
        else if setup.needsAnswers { SetupAnswersView(answers: $answers) { Task { await setup.continueWithAnswers(answers) } } }
        else if setup.canContinue { SetupContinueView { Task { await setup.resume() } } }
        else { SetupIntroView { Task { await setup.check() } } }
      case .checking:
        SetupScreen {
          HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Checking this Mac…") }
        } footer: { EmptyView() }
      case .consent(let check):
        if consented { SetupAnswersView(answers: $answers) { Task { await setup.run(answers) } } }
        else { SetupConsentView(check: check) { consented = true } }
      case .running, .browser, .failed:
        SetupProgressView(steps: setup.steps, phase: setup.phase, action: setup.action, signInError: setup.signInError,
                          downloadProgress: setup.downloadProgress,
                          openAgain: { setup.openAgain() }, sendCode: { code in Task { await setup.sendSignInCode(code) } },
                          retry: { Task { await setup.retry() } }, remove: { confirmRemove = true })
      case .done(let result):
        SetupDoneView(result: result, model: model, setup: setup, lifecycle: LocalLifecycle.shared)
      }
    }
    .frame(minWidth: 640, minHeight: 520)
    .confirmationDialog("Remove Suslik from This Mac?", isPresented: $confirmRemove) {
      Button("Remove Suslik from This Mac", role: .destructive) {
        Task {
          do {
            let gone = try await setup.remove()
            LocalLifecycle.shared.removed(); model.signOut(ifOn: gone); consented = false
          } catch { removeError = PlainReason.of(error) }
        }
      }
    } message: {
      Text("This deletes Suslik's Linux system and its data on this Mac, and signs it out of Tailscale.")
    }
    .alert("Suslik could not be removed", isPresented: Binding(get: { removeError != nil }, set: { if !$0 { removeError = nil } })) {
      Button("OK") {}
    } message: { Text(removeError ?? "") }
  }
}

enum SetupText {
  static func firstName() -> String { NSFullUserName().split(separator: " ").first.map(String.init) ?? "" }

  static func stayOn() -> String {
    String(localized: "Suslik runs on this Mac. While the Mac is asleep or off, Suslik does not answer, in the app or on your phone.")
  }

  /// The runtime download in MB, from the pinned manifest.
  static func downloadMB() -> Int { Int((Double(RuntimeManifest.mac(.current).reduce(0) { $0 + $1.bytes }) / 1_000_000).rounded()) }

  /// The AI provider's name for an id of the setup contract ("claude-subscription" is "Claude").
  static func provider(_ id: String) -> String {
    switch id {
    case "claude-subscription", "anthropic-key", "claude": "Claude"
    case "chatgpt-subscription", "openai-key", "chatgpt": "ChatGPT"
    default: id
    }
  }

  static func title(_ id: String) -> String {
    switch id {
    case "runtime": String(localized: "Download the Linux system")
    case "boot": String(localized: "Start Suslik's Linux system")
    case "docker": String(localized: "Prepare the Linux system")
    case "certificate": String(localized: "Secure public address")
    case "fetch": String(localized: "Download Suslik")
    case "install": String(localized: "Install")
    case "database": String(localized: "Database")
    case "assistant": String(localized: "Assistant")
    case "backups": String(localized: "First backup")
    case "suslik": String(localized: "Suslik server")
    default: String(localized: "A setup step")
    }
  }
}

struct SetupIntroView: View {
  let onContinue: () -> Void

  var body: some View {
    SetupScreen {
      Text("Run Suslik on This Mac").font(.title2.weight(.semibold))
      SetupCard {
        Text("Suslik will run on this Mac, in its own small Linux system. It asks you a few questions, downloads what it needs and starts itself. Your notes, chats and files stay on this Mac, and your phone can reach it through a secure address.")
          .fixedSize(horizontal: false, vertical: true)
      }
      SetupNotice(kind: .info, text: SetupText.stayOn())
    } footer: {
      Spacer(minLength: 0)
      Button("Continue", action: onContinue).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
    }
  }
}

/// An earlier setup stopped before it finished (the app quit, the Mac restarted): continue it, never start over.
struct SetupContinueView: View {
  let onContinue: () -> Void

  var body: some View {
    SetupScreen {
      Text("Setup did not finish").font(.title2.weight(.semibold))
      SetupCard {
        Text("Suslik was being set up on this Mac when the app stopped. Continue where it left off; if the server needs your answers again, Suslik asks for them.")
          .fixedSize(horizontal: false, vertical: true)
      }
      SetupNotice(kind: .info, text: SetupText.stayOn())
    } footer: {
      Spacer(minLength: 0)
      Button("Continue Setup", action: onContinue).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
    }
  }
}

/// Setup finished earlier: where Suslik is, whether it runs, and the way to its controls.
struct SetupInstalledView: View {
  @Bindable var lifecycle: LocalLifecycle
  @Environment(\.openSettings) private var openSettings
  /// Where "Open Settings" lands: the tab that is this Mac's Suslik and nothing else.
  static let settingsTab = SettingsTab.thisMac
  /// The status card's line: the address is the line under the title already, so it is not said twice.
  var statusLine: String { lifecycle.status(withAddress: false) }

  var body: some View {
    SetupScreen {
      VStack(alignment: .leading, spacing: 4) {
        Text("Suslik is installed on this Mac").font(.title2.weight(.semibold))
        if let a = lifecycle.address {
          Text(verbatim: "https://\(a)").font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
      }
      SetupCard(title: String(localized: "Status")) {
        HStack(spacing: 8) {
          if lifecycle.busy != nil { ProgressView().controlSize(.small) }
          Text(statusLine).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .setupFrame("installed-status")
      }
      SetupNotice(kind: .info, text: SetupText.stayOn())
    } footer: {
      Spacer(minLength: 0)
      Button("Open Settings") {
        SettingsRouter.shared.tab = Self.settingsTab
        openSettings()
      }
      if lifecycle.vmState == .stopped {
        Button("Start Suslik") { Task { await lifecycle.start() } }
          .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(lifecycle.busy != nil)
      }
    }
    .task { await lifecycle.refresh() }
  }
}

struct SetupConsentView: View {
  let check: MachineCheck
  let onContinue: () -> Void

  var body: some View {
    SetupScreen {
      Text("Before Suslik downloads anything").font(.title2.weight(.semibold))
      SetupCard {
        let mb = SetupText.downloadMB()
        Text("Suslik needs a small Linux system to run in. It will download Colima, the open-source tool that runs it (about \(mb) MB), and a Linux image (about 300 MB) into Application Support and a hidden .suslik folder in your home folder, and use up to 4 GB of memory and up to 60 GB of disk as it grows. Nothing is installed system-wide and no administrator password is needed.")
          .fixedSize(horizontal: false, vertical: true)
        if !check.found.isEmpty {
          let names = check.found.formatted(.list(type: .and))
          Text("\(names) is installed. Suslik still uses its own small Linux system, because its server needs Linux.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      ForEach(check.problems, id: \.self) { SetupNotice(kind: .warning, text: $0) }
      ForEach(check.notes, id: \.self) { SetupNotice(kind: .info, text: $0) }
    } footer: {
      Spacer(minLength: 0)
      Button("Download and Continue", action: onContinue).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
        .disabled(!check.problems.isEmpty)
    }
  }
}

/// The steps, a hand-off to the browser when there is one, and the failure with its log when a step failed.
struct SetupProgressView: View {
  let steps: [SetupStep]
  let phase: LocalSetup.Phase
  var action: SetupAction?
  var signInError: String?
  var downloadProgress: Double = 0
  var openAgain: () -> Void = {}
  var sendCode: (String) -> Void = { _ in }
  var retry: () -> Void = {}
  var remove: () -> Void = {}
  @State private var pasted = ""

  var body: some View {
    SetupScreen {
      Text("Setting up Suslik").font(.title2.weight(.semibold))
      SetupCard {
        ForEach(steps, id: \.id) { step in
          SetupStepRow(step: step, title: SetupText.title(step.id), detail: detail(step))
        }
        if let runtime = steps.first(where: { $0.id == "runtime" }), runtime.state == .running, downloadProgress > 0 {
          ProgressView(value: min(downloadProgress, 1))
        }
      }
      if case .browser(let url, let reason) = phase { handoff(url, reason) }
      if case .failed(let f) = phase { failure(f) }
    } footer: {
      switch phase {
      case .failed:
        Button("Remove Suslik from This Mac", role: .destructive, action: remove)
        Spacer(minLength: 0)
        Button("Try Again", action: retry).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
      case .browser:
        Text("Keep this Mac awake and online.").font(.callout).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Button("Open Again", action: openAgain)
      default:
        Text("Keep this Mac awake and online while Suslik sets up.").font(.callout).foregroundStyle(.secondary)
        Spacer(minLength: 0)
      }
    }
  }

  private func detail(_ step: SetupStep) -> String? {
    guard step.id == "runtime", step.state == .running, downloadProgress > 0 else { return nil }
    return String(localized: "Downloading \(Int((min(downloadProgress, 1) * 100).rounded()))%")
  }

  @ViewBuilder private func handoff(_ url: URL, _ reason: BrowserReason) -> some View {
    switch reason {
    case .tailscaleSignIn:
      SetupCard(title: String(localized: "Sign in to Tailscale")) {
        Text("Your browser opened Tailscale's sign-in page. Sign in (it is free); Suslik continues by itself.")
        link(url)
      }
    case .funnelApproval:
      SetupCard(title: String(localized: "Allow the public address")) {
        Text("Tailscale asks you once to allow Funnel for this Mac. Approve it in your browser; Suslik continues by itself.")
        link(url)
      }
    case .aiSignIn(let provider, let code):
      SetupCard(title: Self.signInTitle(provider)) {
        Text("Your browser opened the sign-in page. Sign in and approve Suslik.")
        link(url)
        if let code = code ?? action?.userCode {
          Text(code).font(.system(size: 30, weight: .semibold, design: .monospaced)).textSelection(.enabled)
        }
        if action?.needsCode == true {
          HStack {
            SecureField("Paste the code Claude shows", text: $pasted).textFieldStyle(.roundedBorder)
            Button("Send") { sendCode(pasted); pasted = "" }.disabled(pasted.trimmingCharacters(in: .whitespaces).isEmpty)
          }
          if let signInError { Text(signInError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
      }
    }
  }

  private func link(_ url: URL) -> some View {
    Link(url.absoluteString, destination: url).lineLimit(2).truncationMode(.middle).font(.callout)
  }

  static let logHeight: CGFloat = 120

  /// "Sign in to Claude": the provider's name for the contract's id.
  static func signInTitle(_ provider: String) -> String { String(localized: "Sign in to \(SetupText.provider(provider))") }

  @ViewBuilder private func failure(_ f: SetupFailure) -> some View {
    SetupCard(title: String(localized: "\(SetupText.title(f.step)) did not finish")) {
      Text(f.message.isEmpty ? String(localized: "Something went wrong.") : f.message)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    if !f.logTail.isEmpty {
      SetupCard(title: String(localized: "Details for support")) {
        ScrollView {
          Text(f.logTail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentMargins(.vertical, 2, for: .scrollContent)
        .defaultScrollAnchor(.bottom)
        // Short enough that the whole card fits above the footer in a 760-point window; it scrolls inside.
        .frame(height: Self.logHeight)
        .setupFrame("log-tail")
      }
    }
  }
}
