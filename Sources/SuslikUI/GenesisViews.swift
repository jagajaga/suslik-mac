import CirclesCore
import SwiftUI
import SuslikKit
#if os(iOS)
import VisionKit
#endif

// feature: approvers.manage, approvers.recovery
/// Enrolling this device (spec §8.2, §15.1 first run steps 2–3): the Mac types the terminal's code; a phone scans its
/// QR or types it. On a server without a shell, the trust-on-first-use warning comes first. Then the recovery code,
/// shown once and typed back, and the number to compare with the terminal's. The words of the warning, the compare
/// line and a mismatch are app-local (spec §15.2); the rest are the server's.
struct GenesisSheet: View {
  @State var flow: GenesisFlow
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var typed = ""
  @State private var back = ""
  /// The recovery code he typed is not the one shown.
  @State private var differs = false
  @State private var scanning = false

  /// What is asked last: set once the set-up is done, so that the step stays as it is while it is signed.
  @State private var needs: [AnswerNeed] = []

  var body: some View {
    if !needs.isEmpty { AnswerNeedSheet(model: model, needs: needs, step: true, close: close) } else { steps }
  }

  private var steps: some View {
    let w = model.local
    return SecretsSheet(title: title, width: 500, action: action, canAct: canAct && !flow.working, act: act, closeTitle: model.word("cancel"), close: close) {
      switch flow.step {
      case .code:
        if let note = flow.codeNote {
          Label { Text(note).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "clock.arrow.circlepath") }
            .foregroundStyle(SecretsBadge.amberText).contrastProbe("genesis code note")
        }
        // "The code expired. Run the login again." is said above already
        if !flow.codeEnded { ContourIntro(text: flow.answer?["text"]?.string ?? model.state?["text"]?.string ?? "") }
        CodeField(label: model.word("genesis.typeCode"), text: $typed)
        #if os(iOS)
        if CodeScanner.available {
          Button { scanning = true } label: { Label(model.word("scan"), systemImage: "qrcode.viewfinder") }.buttonStyle(.bordered)
        }
        #endif
      case .tofu:
        Label { Text(w("tofu.title")).font(.headline) } icon: { Image(systemName: "exclamationmark.triangle") }.foregroundStyle(MemoryRow.amber)
        Text(w("tofu.text")).fixedSize(horizontal: false, vertical: true).contrastProbe("tofu text")
      case .recovery(let code):
        ContourIntro(text: model.word("recoveryShown"))
        GuardedCode(code: code)
        // feature: approvers.recovery
        ContourIntro(text: w("genesis.keepCode"))
      case .typeBack:
        ContourIntro(text: model.word("recoveryTypeBack"))
        typedCode
      case .typeWritten:
        // feature: approvers.recovery
        ContourIntro(text: model.word("genesis.typeWritten"))
        typedCode
        Divider()
        Button { Task { await flow.makeNew() } } label: { Text(model.word("genesis.makeNew")).fixedSize(horizontal: false, vertical: true) }
          .buttonStyle(.bordered).disabled(flow.working)
        ContourIntro(text: model.word("genesis.oldVoid"))
      case .compare(let short):
        Text(w("genesis.compare")).fixedSize(horizontal: false, vertical: true)
        Text(short).font(.title2.monospaced()).contrastProbe("genesis number")
        ProgressView().controlSize(.small)
      case .done:
        Label(model.word("done"), systemImage: "checkmark.seal").foregroundStyle(MemoryRow.green)
      case .failed(let why):
        Label { Text(why).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "xmark.octagon") }.foregroundStyle(SecretsBadge.badText)
      }
    }
    .sheetWidth(500)
    .task { await flow.start() }
    .task {
      // the captures: a code that isn't the one he was shown, and what the sheet says
      guard CirclesCapture.circlesSheet != nil, flow.step == .typeWritten else { return }
      back = "QK3FT 7MZPA 2XWDC LR5YB 4HNGV E"
      try? await Task.sleep(for: .milliseconds(300))
      differs = true
    }
    .task(id: stepKey) { await flow.follow() }
    .onChange(of: flow.step) { _, now in
      (back, differs) = ("", false)
      if now == .code { typed = "" }
    }
    .onChange(of: back) { _, now in if !now.isEmpty { differs = false } }
    .onChange(of: flow.ready) { _, ready in if ready { needs = model.answerNeeds } }
    #if os(iOS)
    .sheet(isPresented: $scanning) {
      CodeScanner { text in scanning = false; Task { await flow.takeCode(text) } }
    }
    #endif
  }

  @ViewBuilder private var typedCode: some View {
    CodeField(label: model.word("recoveryCode"), text: $back)
    if differs {
      Text(model.word("genesis.wrongCode")).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).contrastProbe("genesis wrong code")
    }
    if flow.working { ProgressView().controlSize(.small) }
  }

  private var stepKey: String { "\(flow.step)" }
  /// the set-up screen's own title (title.state), as the state answer carries it
  /// What the step does: the recovery code's steps are titled so, never with the section's name alone.
  private var title: String {
    switch flow.step {
    case .recovery, .typeBack, .typeWritten: model.word("recoveryCode")
    default: model.state?["title"]?.string ?? model.word("title.state")
    }
  }

  private var action: String? {
    switch flow.step {
    case .code: model.word("confirm")
    case .tofu: model.local("tofu.continue")
    case .recovery: model.word("done")
    case .typeBack, .typeWritten: model.word("confirm")
    default: nil
    }
  }

  private var canAct: Bool {
    switch flow.step {
    case .code: !typed.isEmpty
    case .typeBack, .typeWritten: !back.isEmpty
    default: true
    }
  }

  private func act() {
    switch flow.step {
    case .code: Task { await flow.takeCode(typed) }
    case .tofu: Task { await flow.trustOnFirstUse() }
    case .recovery: flow.wroteItDown()
    case .typeBack: Task { differs = await !flow.typedBack(back) }
    case .typeWritten: Task { differs = await !flow.typedWritten(back) }
    default: break
    }
  }
}

/// Adding a device both ways (spec §8.2): the new device shows its one-time code, also as a QR; an enrolled device scans
/// it (phones) or types it (the Mac), compares the new device's number, and signs `approver.add`. Scanned or typed, the
/// code does the same: the new device's keys and this one's pins go through the relay under it, so neither device takes
/// the other's word from the server.
struct AddDeviceSheet: View {
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var offered: String?
  @State private var typed = ""
  @State private var name = ""
  @State private var found: (pub: String, agree: String, secret: Data)?
  /// The new device is signed in; only its pins still have to reach it.
  @State private var added = false
  @State private var working = false
  @State private var problem: String?
  @State private var scanning = false

  var body: some View {
    SecretsSheet(title: model.word("addDevice"), width: 500, action: model.canApprove ? model.word("confirm") : nil,
                 canAct: model.canApprove && !working && (found != nil ? !name.isEmpty : !typed.isEmpty), act: act, closeTitle: model.word("cancel"),
                 close: close) {
      if model.canApprove {
        if let f = found {
          Text(model.local("genesis.compare")).fixedSize(horizontal: false, vertical: true)
          Text(Self.number(f.pub)).font(.title3.monospaced())
          TextField(model.word("name"), text: $name).textFieldStyle(.roundedBorder).disabled(added)
        } else {
          CodeField(label: model.word("device.typeCode"), text: $typed)
          #if os(iOS)
          if CodeScanner.available {
            Button { scanning = true } label: { Label(model.word("scan"), systemImage: "qrcode.viewfinder") }.buttonStyle(.bordered)
          }
          #endif
        }
      } else if let offered {
        // the new device: its code and QR, for the enrolled one, and its own number to compare
        GuardedCode(code: offered, qr: (CirclesModel.deviceQR(code: offered), model.word("qr")))
        if let pub = model.device.pub { Text(Self.number(pub)).font(.callout.monospaced()).foregroundStyle(SecretsBadge.quietText) }
      }
      if working { ProgressView().controlSize(.small) }
      if let problem { Text(problem).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
    }
    .sheetWidth(500)
    .task {
      guard !model.canApprove else { return }
      offered = await model.offerThisDevice()
      if offered == nil { problem = model.needsServer; return }
      // the pins come back from the enrolled device once it signed
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3))
        if await model.takePins() { close(); return }
      }
    }
    #if os(iOS)
    .sheet(isPresented: $scanning) {
      CodeScanner { text in scanning = false; take(text) }
    }
    #endif
  }

  /// The short number both devices show for the new device's key.
  static func number(_ pub: String) -> String { Genesis.shortFingerprint(Bytes.hex(Bytes.sha256((try? Bytes.unb64u(pub)) ?? Data()))) }

  /// The new device's code, typed or scanned: its keys from the relay, checked under it.
  private func take(_ code: String) {
    run {
      found = await model.takePending(code: code)
      if found == nil { problem = model.local("genesis.mismatch") }
    }
  }

  private func act() {
    guard let f = found else { take(typed); return }
    run {
      if !added { added = await model.addApprover(pub: f.pub, agreementPub: f.agree, name: name) }
      guard added else { problem = model.notice?.text ?? model.local("genesis.mismatch"); return }
      // signed once: a relay that did not take the pins is only asked again
      if await model.sendPins(secret: f.secret) { close() } else { problem = model.needsServer }
    }
  }

  private func run(_ f: @escaping @MainActor () async -> Void) {
    problem = nil
    working = true
    Task { await f(); working = false }
  }
}

/// Recovery on a new device: the recovery code typed; the blob opened here signs this device in.
struct RecoverSheet: View {
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var code = ""
  @State private var problem: String?
  @State private var working = false

  var body: some View {
    SecretsSheet(title: model.word("recover"), width: 460, action: model.word("confirm"), canAct: !code.isEmpty && !working, act: act,
                 closeTitle: model.word("cancel"), close: close) {
      CodeField(label: model.word("recoveryCode"), text: $code)
      if working { ProgressView().controlSize(.small) }
      if let problem { Text(problem).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
    }
    .sheetWidth(460)
  }

  private func act() {
    working = true
    Task {
      problem = await model.recover(code: code)
      working = false
      if problem == nil { close() }
    }
  }
}

#if os(iOS)
// iOS only: the Mac never scans (spec §15.3); it types the code instead.
/// The camera reading one QR code (VisionKit), for the terminal's enrolment code and another device's.
struct CodeScanner: UIViewControllerRepresentable {
  let found: (String) -> Void

  static var available: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, isHighlightingEnabled: true)
    vc.delegate = context.coordinator
    try? vc.startScanning()
    return vc
  }

  func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

  func makeCoordinator() -> Coordinator { Coordinator(found: found) }

  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    let found: (String) -> Void
    var done = false
    init(found: @escaping (String) -> Void) { self.found = found }
    func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
      for case .barcode(let b) in items {
        if let v = b.payloadStringValue, !done { done = true; found(v) }
      }
    }
  }
}
#endif

/// "New recovery code" (spec §8.2): the current code typed; the new one shown, then typed back, and only then sent. The
/// old code keeps working for the 24 hours the rotation waits. While no answer says whether the new one was taken, the
/// sheet stays with that code on it and tries again at his tap.
struct RotateRecoverySheet: View {
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var current = ""
  @State private var made: CirclesModel.NewRecovery?
  @State private var typedBack: String?
  @State private var problem: String?
  /// Sent with no answer: the code may be the one in force, so it is on screen again, beside the retry.
  @State private var unknown = false
  @State private var working = false

  var body: some View {
    SecretsSheet(title: model.word("newRecoveryCode"), width: 500, action: action, canAct: canAct, act: act, closeTitle: model.word("cancel"), close: close) {
      if let made, typedBack == nil || unknown {
        ContourIntro(text: model.word("recoveryShown"))
        GuardedCode(code: made.code)
        // feature: approvers.recovery
        ContourIntro(text: model.local("genesis.keepCode"))
      } else if made != nil {
        ContourIntro(text: model.word("recoveryTypeBack"))
        CodeField(label: model.word("recoveryCode"), text: Binding(get: { typedBack ?? "" }, set: { typedBack = $0; problem = nil }))
      } else {
        ContourIntro(text: model.word("genesis.typeWritten"))
        CodeField(label: model.word("recoveryCode"), text: $current)
      }
      if working { ProgressView().controlSize(.small) }
      if let problem { Text(problem).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
    }
    .sheetWidth(500)
    .onAppear {
      guard CirclesCapture.recoveryTyped, made == nil, let code = DemoBackend.circlesRecoveryCode else { return }
      current = code
      act()
    }
  }

  private var action: String { made != nil && typedBack == nil ? model.word("done") : model.word("confirm") }

  private var canAct: Bool {
    if working { return false }
    if made == nil { return !current.isEmpty }
    return typedBack.map { !$0.isEmpty } ?? true
  }

  private func act() {
    if made != nil, typedBack == nil { typedBack = ""; return }
    problem = nil
    working = true
    Task {
      if let made, let back = typedBack {
        switch await model.rotate(made, typedBack: back) {
        case .done: close()
        case .differs: (problem, typedBack) = (model.local("genesis.mismatch"), "")
        // named before it is signed: the same button then sends it
        case .came(let keys):
          problem = model.cameLine(keys)
          self.made?.seen.formUnion(keys)
        case .unknown(let why): (problem, unknown) = (why, true)
        // refused for good: this code will never work, so it goes
        case .refused(let why): (problem, self.made, typedBack, unknown) = (why, nil, nil, false)
        }
      } else {
        made = await model.newRecovery(current: current)
        if made == nil { problem = model.notice?.text }
      }
      working = false
    }
  }
}

/// A trip added by hand: the dates, the country and the city, and which contours it may come from.
struct AddTripSheet: View {
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var from = Date()
  @State private var to = Date().addingTimeInterval(3 * 86_400)
  @State private var country = ""
  @State private var city = ""

  var body: some View {
    let w = model.local
    SecretsSheet(title: model.word("trips"), width: 460, action: model.word("save"), canAct: !country.isEmpty && to >= from,
                 act: act, closeTitle: model.word("cancel"), close: close) {
      DatePicker(model.word("trips"), selection: $from, displayedComponents: .date).labelsHidden()
      DatePicker(model.word("trips"), selection: $to, in: from..., displayedComponents: .date).labelsHidden()
      TextField(w.precision("country"), text: $country).textFieldStyle(.roundedBorder)
      TextField(w.precision("city"), text: $city).textFieldStyle(.roundedBorder)
    }
    .sheetWidth(460)
  }

  private func act() {
    let f = When.ymd(from), t = When.ymd(to)
    Task {
      await model.addTrip(from: f, to: t, country: country, city: city, contours: [])
      close()
    }
  }
}

/// Where a code is typed: the digits in a fixed width, its prompt in the text's own (in a fixed width "Введите код с
/// другого устройства" was cut on the iPhone SE).
struct CodeField: View {
  let label: String
  @Binding var text: String
  var body: some View {
    TextField(label, text: $text).textFieldStyle(.roundedBorder).font(text.isEmpty ? .body : .body.monospaced()).autocorrectionDisabled()
  }
}
