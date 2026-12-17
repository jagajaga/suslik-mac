import SwiftUI
import CirclesCore
import SuslikKit

// feature: settings.backups
/// Settings ▸ Backups (the Mac's tab, the iPhone's page): the banner, the last backup and restore test, where backups
/// go, Back up now and the backup key, all from the server's summary through BackupPage (SuslikKit), in the same words
/// as the Android app. The key opens in KeyPanel, the one key sheet.
///
/// Built from the shared pieces of Settings (the standard grouped Form, SecretsBadge states), as Settings ▸ Updates is.
public struct BackupsSettings: View {
  @State private var model: BackupsModel
  @State private var keyOpen = false
  /// Change where backups go, while open; a capture's form comes filled in.
  @State private var destination: DestinationOpen?
  let demo: Bool
  /// The captures: the next page opened shows the key sheet at once (the demo's invented key).
  @MainActor public static var openKeyFirst = false
  /// The captures: the next page opened shows Change where backups go at once, filled in for this picture
  /// (BackupDestinationFlow.pictures; the demo's invented keys).
  @MainActor public static var openDestinationFirst: String?
  /// A copy's add-on sheet (or the approval sheet of one just proposed), drawn by Connections' own sheets.
  @State private var copySheet: MoreSheet?
  @State private var connections: ConnectionsModel?
  /// The captures: the next page opened is scrolled to its Copies.
  @MainActor public static var showCopiesFirst = false
  static let copiesAnchor = "backup-copies"

  public init(backend: Backend) {
    _model = State(initialValue: BackupsModel(backend: backend))
    demo = backend is DemoBackend
  }

  /// For pictures and tests: a model already read.
  init(model: BackupsModel, keyOpen: Bool = false) {
    _model = State(initialValue: model)
    _keyOpen = State(initialValue: keyOpen)
    demo = model.backend is DemoBackend
  }

  public var body: some View {
    let page = model.page
    ScrollViewReader { proxy in
      form(page)
        // The captures: once the copies are in and the page's push has settled (a scroll asked for during it is
        // dropped).
        .task(id: page.copies != nil) {
          guard page.copies != nil, Self.showCopiesFirst, demo else { return }
          try? await Task.sleep(nanoseconds: 800_000_000)
          Self.showCopiesFirst = false
          proxy.scrollTo(Self.copiesAnchor, anchor: .top)
        }
    }
  }

  private func form(_ page: BackupPage) -> some View {
    Form {
      if !model.loaded {
        Section { HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(SecretsBadge.quietText) } }
      } else if let problem = model.loadProblem, model.summary == nil {
        Section {
          HStack {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText)
            Spacer()
            Button("Try Again") { Task { await model.load() } }
          }
        }
      } else {
        Section {
          SecretsBadge(text: page.banner.text, tone: Self.tone(page.banner.tone), probe: "backups banner", wraps: true)
            .font(.body)
            .padding(.vertical, 2)
        }
        Section("Status") {
          row(page.lastBackup)
          if let r = page.running { row(r) }
          row(page.restoreTest)
          if let p = page.proven {
            Text(p).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          }
        }
        Section("Where backups go") {
          if let d = page.destination { place(d) }
          row(page.mainCopy)
          // A server with copies lists them below; an older one says its second copy here.
          if page.copies == nil { row(page.secondCopy) }
          if let change = page.changeDestination {
            Button(change) { destination = DestinationOpen() }
          }
        }
        // (The captures scroll here: the Copies follow, under their header.)
        .id(Self.copiesAnchor)
        if let copies = page.copies { copiesSection(copies, add: page.addCopy) }
        if let b = page.backUpNow { backUpNow(b) }
        if let k = page.key { key(k) }
      }
    }
    .formStyle(.grouped)
    // Read now, then again while a backup runs (its result shows when it is recorded), and now and then otherwise.
    .task {
      await model.load()
      if Self.openKeyFirst && demo {
        Self.openKeyFirst = false
        // After the page's push has settled: a sheet asked for during it is dropped.
        try? await Task.sleep(nanoseconds: 800_000_000)
        keyOpen = true
      }
      if let name = Self.openDestinationFirst, demo {
        Self.openDestinationFirst = nil
        // The checking picture: the demo's check lasts long enough to be seen.
        await (model.backend as? DemoBackend)?.demoBackupCheck(seconds: name == "checking" ? 120 : 0)
        try? await Task.sleep(nanoseconds: 800_000_000)
        destination = DestinationOpen(picture: Self.pictureFlow(name, backend: model.backend, first: model.summary?.destination == nil))
      }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: UInt64((model.summary?.running != nil ? 10 : 60) * 1_000_000_000))
        guard !Task.isCancelled else { return }
        await model.load()
      }
    }
    .sheet(item: $copySheet, onDismiss: { Task { await model.load() } }) { s in
      if let connections { MoreSheetContent(sheet: s, model: connections) { copySheet = nil } }
    }
    .sheet(isPresented: $keyOpen, onDismiss: { Task { await model.load() } }) {
      KeyPanel(spec: .backup, backend: model.backend, demo: demo) { keyOpen = false }
    }
    .sheet(item: $destination, onDismiss: { Task { await model.load() } }) { open in
      if let picture = open.picture {
        BackupDestinationPanel(flow: picture) { destination = nil }
      } else {
        BackupDestinationPanel(backend: model.backend, demo: demo, first: model.summary?.destination == nil) { destination = nil }
      }
    }
  }

  /// The captures' form: filled in for [picture], and sent when the picture is of it sent (checking, refused).
  static func pictureFlow(_ picture: String, backend: SectionsBackend, first: Bool) -> BackupDestinationFlow {
    let flow = BackupDestinationFlow(first: first, changes: ConnectorChanges(secrets: SecretsModel(backend: backend, signer: DemoSigner.shared),
                                                                           demoSetUpCode: DemoSecrets.code))
    if flow.fillForPicture(picture) { Task { await flow.send() } }
    return flow
  }

  /// Where backups go: the place, and under it its host or what it means, as the section's first row.
  private func place(_ l: BackupPage.Line) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      // A bucket's name is never broken at its hyphens ("suslik-" / "backup-…" on the iPhone SE).
      Text(verbatim: l.value.replacingOccurrences(of: "-", with: "\u{2011}")).foregroundStyle(l.tone == .quiet || l.tone == .good ? Color.primary : Self.color(l.tone)).fixedSize(horizontal: false, vertical: true)
        .contrastProbe("backups place")
      if let d = l.detail {
        Text(d).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func row(_ l: BackupPage.Line) -> some View {
    LabeledContent {
      VStack(alignment: .trailing, spacing: 2) {
        // A bucket's name is never broken at its hyphens ("suslik-" / "backup-…" on the iPhone SE).
      Text(verbatim: l.value.replacingOccurrences(of: "-", with: "\u{2011}")).foregroundStyle(Self.color(l.tone)).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
        if let d = l.detail {
          Text(d).font(.callout).foregroundStyle(Self.color(l.tone == .good ? .quiet : l.tone)).multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    } label: {
      Text(l.title)
    }
  }

  /// Copies: one row per copy of the backup (his add-ons), each opening its add-on's sheet, and "Add a Copy" with its
  /// places, which proposes one and opens its approval sheet. feature: settings.backups
  @ViewBuilder private func copiesSection(_ copies: [BackupPage.CopyRow], add: [CopyKind]?) -> some View {
    Section {
      ForEach(copies) { r in
        Button { open(.connector(r.id)) } label: {
          HStack(alignment: .center, spacing: 8) {
            row(r.line).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText).accessibilityHidden(true)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Opens its add-on"))
      }
      if copies.isEmpty {
        Text("No copies yet.").foregroundStyle(SecretsBadge.quietText)
      }
      if let add {
        HStack(spacing: 10) {
          Menu("Add a Copy…") {
            ForEach(add) { k in Button(k.title) { addCopy(k) } }
          }
          // A button like the page's others (Back up now), not a pop-up.
          .menuStyle(.button)
          .menuIndicator(.hidden)
          .fixedSize()
          .disabled(model.adding)
          if model.adding { ProgressView().controlSize(.small) }
        }
      }
      if let e = model.addProblem {
        Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
      }
    } header: {
      Text("Copies")
    } footer: {
      Text("Each copy is one of your add-ons: after every nightly backup it copies the encrypted backup to a place of yours, such as Dropbox.")
        .foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
    }
  }

  /// Connections' model, read now: the sheets it draws need the add-on's row.
  private func connectionsModel() async -> ConnectionsModel {
    let m = connections ?? ConnectionsModel(backend: model.backend)
    connections = m
    await m.load()
    return m
  }

  private func open(_ s: MoreSheet) {
    Task {
      _ = await connectionsModel()
      copySheet = s
    }
  }

  private func addCopy(_ k: CopyKind) {
    Task {
      let m = await connectionsModel()
      let taken = Set(m.list?.more?.connectors.map(\.id) ?? [])
      if let id = await model.addCopy(k, taken: taken) {
        await m.load()
        copySheet = .proposal(id)
      }
    }
  }

  @ViewBuilder private func backUpNow(_ b: BackupPage.BackUpNow) -> some View {
    Section {
      HStack(spacing: 10) {
        Button("Back up now") { Task { await model.backUpNow() } }
          .disabled(!b.enabled || model.starting)
        if model.starting { ProgressView().controlSize(.small) }
      }
      if let a = model.answer {
        Text(a.text).font(.callout).foregroundStyle(a.ok ? SecretsBadge.quietText : SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true)
      } else if let why = b.why {
        Text(why).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      }
    } footer: {
      Text(b.footnote).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private func key(_ k: BackupPage.Key) -> some View {
    Section {
      LabeledContent {
        Text(k.status).foregroundStyle(Self.color(k.tone)).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
      } label: {
        Text("Backup key")
      }
      if let p = k.problem {
        Text(p).font(.callout).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true)
      }
      if let title = k.button {
        Button(title) { keyOpen = true }
      }
    } header: {
      Text("Backup key")
    } footer: {
      Text(BackupPage.keyNote).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
    }
  }

  static func tone(_ t: BackupPage.Tone) -> SecretsBadge.Tone {
    switch t {
    case .good: .good
    case .warn: .warn
    case .bad: .bad
    case .quiet: .off
    }
  }

  /// Change where backups go, open (its own value each time, so the sheet always shows the form it was opened with).
  struct DestinationOpen: Identifiable {
    let id = UUID()
    var picture: BackupDestinationFlow?
  }

  static func color(_ t: BackupPage.Tone) -> Color {
    switch t {
    case .good, .quiet: SecretsBadge.quietText
    case .warn: SecretsBadge.warnText
    case .bad: SecretsBadge.badText
    }
  }
}

/// The one key sheet (a key shown once, then confirmed): its title, its two signed changes and its words come from a
/// KeySheetSpec, so the backup key's and, later, the vault key's are the same sheet.
///
/// The key is drawn in a monospaced grid of numbered groups of 8, never selectable, and protected from capture: on the
/// Mac the sheet's own window is left out of screenshots, recordings and screen sharing (NoCaptureWindow); on the
/// iPhone it is blanked while the screen is captured, hidden after a screenshot, and blurred in the app switcher. It
/// lives in the flow only while shown: never in saved or restored state, never logged.
public struct KeyPanel: View {
  @State private var flow: KeySheetFlow
  let close: () -> Void
  @State private var typed: [Int: String] = [:]
  @State private var code = ""
  @Environment(\.scenePhase) private var phase
  #if os(iOS)
  @Environment(\.isSceneCaptured) private var captured
  #endif

  public init(spec: KeySheetSpec, backend: SectionsBackend, demo: Bool, close: @escaping () -> Void) {
    let secrets = SecretsModel(backend: backend, signer: demo ? DemoSigner.shared : MacKeySigner())
    _flow = State(initialValue: KeySheetFlow(spec: spec, secrets: secrets, demoSetUpCode: demo ? DemoSecrets.code : nil))
    self.close = close
  }

  /// For pictures and tests: a flow already at its step.
  init(flow: KeySheetFlow, close: @escaping () -> Void = {}) {
    _flow = State(initialValue: flow)
    self.close = close
  }

  public var body: some View {
    sheet
      .outOfCaptures { flow.screenshotTaken() }
      .task { if flow.step == .asking && flow.key == nil && !flow.working && flow.problem == nil { await flow.start() } }
      // Closing drops the key and what was typed.
      .onDisappear { flow.close(); typed = [:]; code = "" }
  }

  @ViewBuilder private var sheet: some View {
    switch flow.step {
    case .asking:
      SecretsSheet(title: flow.spec.title, width: 520, action: flow.problem == nil ? nil : String(localized: "Try Again"),
                   canAct: !flow.working, act: retry, closeTitle: String(localized: "Cancel"), close: finish) {
        if let p = flow.problem {
          Text(p).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
        } else {
          HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Waiting for your server…").foregroundStyle(SecretsBadge.quietText) }
            .font(.callout)
        }
      }
    case .setUp:
      SecretsSheet(title: flow.spec.title, width: 520, action: String(localized: "Set Up"),
                   canAct: code.filter(\.isNumber).count == 6 && !flow.working, act: setUp, close: finish) {
        MacSetUpStep(intro: Self.setUpIntro, code: $code, working: flow.working, problem: flow.problem)
      }
    case .showing:
      SecretsSheet(title: flow.spec.title, width: 520, action: String(localized: "I've saved it"), canAct: true, act: saved,
                   close: finish, back: copyButton) {
        Text(flow.spec.intro).fixedSize(horizontal: false, vertical: true).contrastProbe("key intro")
        if flow.hiddenAfterScreenshot {
          HiddenAfterScreenshot()
        } else if let k = flow.key {
          KeyGrid(groups: k.groups, hidden: hidden)
        }
        if flow.copied { CopiedForAMinute() }
      }
    case .confirming:
      SecretsSheet(title: flow.spec.title, width: 520, action: String(localized: "Confirm"), canAct: canConfirm, act: confirm, close: finish) {
        Text(KeyText.ask(flow.asked)).fixedSize(horizontal: false, vertical: true).contrastProbe("key ask")
        ForEach(flow.asked, id: \.self) { n in
          VStack(alignment: .leading, spacing: 4) {
            Text("Group \(n)").font(.callout).foregroundStyle(SecretsBadge.quietText)
            TextField(text: Binding(get: { typed[n] ?? "" }, set: { typed[n] = $0 }), prompt: Text(verbatim: "")) { Text("Group \(n)") }
              .textFieldStyle(.roundedBorder).font(.body.monospaced()).autocorrectionDisabled()
              #if os(iOS)
              .textInputAutocapitalization(.never)
              #endif
          }
        }
        if flow.working { ProgressView().controlSize(.small) }
        if let p = flow.problem {
          Text(p).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
        }
      }
    case .confirmed:
      SecretsSheet(title: flow.spec.title, width: 520, close: finish) {
        SecretsBadge(text: String(localized: "Confirmed."), tone: .good, probe: "key confirmed")
      }
    }
  }

  /// The key is not drawn: the screen is being captured (iPhone), or the app is not in front (its app-switcher
  /// picture).
  private var hidden: Bool {
    #if os(iOS)
    captured || phase != .active
    #else
    false
    #endif
  }

  private var canConfirm: Bool {
    !flow.working && flow.asked.allSatisfy { !(typed[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
  }

  static var setUpIntro: String {
    #if os(macOS)
    String(localized: "Showing the key needs a Mac you set up. Set this one up once: type the 6-digit code from your authenticator app.")
    #else
    String(localized: "Showing the key needs an iPhone you set up. Set this one up once: type the 6-digit code from your authenticator app.")
    #endif
  }

  /// Copy, while the key is on screen.
  private var copyButton: (String, () -> Void)? {
    guard flow.key != nil else { return nil }
    return (String(localized: "Copy"), copy)
  }

  private func retry() { Task { await flow.start() } }

  private func copy() {
    guard let k = flow.key else { return }
    KeyGuard.copy(k.groups.joined())
    flow.copied = true
  }

  private func saved() {
    typed = [:]
    flow.saved()
  }

  private func confirm() {
    let answers = typed
    Task { await flow.confirm(answers) }
  }

  private func setUp() {
    let c = code.filter(\.isNumber)
    code = ""
    Task { await flow.setUp(code: c, name: Platform.deviceName) }
  }

  private func finish() {
    flow.close()
    typed = [:]
    close()
  }
}

extension View {
  /// Keeps what this view shows out of pictures, as far as the system lets it: the Mac leaves its window out of
  /// screenshots, recordings and screen sharing; the iPhone says when a screenshot was taken ([screenshot]).
  @ViewBuilder func outOfCaptures(screenshot: @escaping () -> Void) -> some View {
    #if os(macOS)
    background(NoCaptureWindow())
    #else
    onReceive(NotificationCenter.default.publisher(for: ScreenshotNotice.name)) { _ in screenshot() }
    #endif
  }
}

struct HiddenAfterScreenshot: View {
  var body: some View {
    Label("Hidden because a screenshot was taken", systemImage: "eye.slash").foregroundStyle(SecretsBadge.warnText)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct CopiedForAMinute: View {
  var body: some View {
    Text("Copied. The clipboard is cleared in 1 minute.").font(.callout).foregroundStyle(SecretsBadge.quietText)
      .fixedSize(horizontal: false, vertical: true)
  }
}

// feature: approvers.recovery, approvers.manage
/// A one-time code on screen (circles' recovery code, a new device's code and its QR), under the key sheet's own
/// protection: the same grid, never selectable, out of captures, blanked while the screen is captured or the app is not in
/// front, gone after a screenshot; Copy keeps it on this device and clears it in a minute.
struct GuardedCode: View {
  let code: String
  /// What the QR beside it holds (the same secret), and its spoken label.
  var qr: (text: String, label: String)?
  @State private var gone = false
  @State private var copied = false
  @Environment(\.scenePhase) private var phase
  #if os(iOS)
  @Environment(\.isSceneCaptured) private var captured
  #endif

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if gone {
        HiddenAfterScreenshot()
      } else {
        if let qr {
          if hidden { RoundedRectangle(cornerRadius: 8).fill(.quaternary).frame(width: 200, height: 200) } else {
            PairQR(text: qr.text, points: 200, frameName: "device-qr", label: qr.label).privacySensitive()
          }
        }
        KeyGrid(groups: TypedCode.grouped(code).components(separatedBy: " "), hidden: hidden)
        Button { KeyGuard.copy(code); copied = true } label: { Text("Copy") }.buttonStyle(.bordered)
        if copied { CopiedForAMinute() }
      }
    }
    .outOfCaptures { gone = true }
  }

  private var hidden: Bool {
    #if os(iOS)
    captured || phase != .active
    #else
    false
    #endif
  }
}

/// The key in numbered groups of 8, monospaced, in as many columns as fit. Not selectable: copying is the sheet's Copy,
/// which keeps it off other devices and clears it.
struct KeyGrid: View {
  let groups: [String]
  /// Blanked (screen captured, app switcher): the groups' places stay, their characters are not drawn.
  let hidden: Bool

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 10) {
      ForEach(Array(groups.enumerated()), id: \.offset) { i, g in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(verbatim: "\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(SecretsBadge.quietText).frame(minWidth: 14, alignment: .trailing)
          Text(verbatim: hidden ? String(repeating: "•", count: g.count) : g).font(.system(.title3, design: .monospaced))
            .lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .combine)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    .blur(radius: hidden ? 8 : 0)
    .privacySensitive()
  }
}
