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
  @State private var scanning = false

  var body: some View {
    let w = model.local
    SecretsSheet(title: title, width: 500, action: action, canAct: canAct && !flow.working, act: act, closeTitle: model.word("cancel"), close: close) {
      switch flow.step {
      case .code:
        ContourIntro(text: flow.answer?["text"]?.string ?? model.state?["text"]?.string ?? "")
        TextField(model.word("typeCode"), text: $typed).textFieldStyle(.roundedBorder).font(.body.monospaced())
          .autocorrectionDisabled()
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
        Text(TypedCode.grouped(code)).font(.title3.monospaced()).textSelection(.enabled).contrastProbe("recovery code")
      case .typeBack:
        ContourIntro(text: model.word("recoveryTypeBack"))
        TextField(model.word("typeCode"), text: $back).textFieldStyle(.roundedBorder).font(.body.monospaced()).autocorrectionDisabled()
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
    .task(id: stepKey) { await flow.follow() }
    #if os(iOS)
    .sheet(isPresented: $scanning) {
      CodeScanner { text in scanning = false; Task { await flow.takeCode(text) } }
    }
    #endif
  }

  private var stepKey: String { "\(flow.step)" }
  private var title: String { model.state?["title"]?.string ?? model.word("approvers") }

  private var action: String? {
    switch flow.step {
    case .code: model.word("confirm")
    case .tofu: model.local("tofu.continue")
    case .recovery: model.word("done")
    case .typeBack: model.word("confirm")
    default: nil
    }
  }

  private var canAct: Bool {
    switch flow.step {
    case .code: !typed.isEmpty
    case .typeBack: !back.isEmpty
    default: true
    }
  }

  private func act() {
    switch flow.step {
    case .code: Task { await flow.takeCode(typed) }
    case .tofu: Task { await flow.trustOnFirstUse() }
    case .recovery: flow.wroteItDown()
    case .typeBack: Task { if await !flow.typedBack(back) { back = "" } }
    default: break
    }
  }
}

/// Adding a device both ways (spec §8.2): this device shows its own QR and a typed code for an enrolled one to take;
/// an enrolled device scans the other's QR (phones) or types its code (the Mac), compares, and signs `approver.add`.
struct AddDeviceSheet: View {
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var offered: String?
  @State private var qr: String?
  @State private var typed = ""
  @State private var name = ""
  @State private var found: (pub: String, agree: String, secret: Data?)?
  @State private var failed = false
  @State private var scanning = false

  var body: some View {
    SecretsSheet(title: model.word("addDevice"), width: 500, action: model.canApprove ? model.word("confirm") : nil,
                 canAct: model.canApprove && (found != nil ? !name.isEmpty : !typed.isEmpty), act: act, closeTitle: model.word("cancel"), close: close) {
      if model.canApprove {
        if let f = found {
          Text(model.local("genesis.compare")).fixedSize(horizontal: false, vertical: true)
          Text(Genesis.shortFingerprint(Bytes.hex(Bytes.sha256((try? Bytes.unb64u(f.pub)) ?? Data())))).font(.title3.monospaced())
          TextField(model.word("name"), text: $name).textFieldStyle(.roundedBorder)
        } else {
          TextField(model.word("typeCode"), text: $typed).textFieldStyle(.roundedBorder).font(.body.monospaced()).autocorrectionDisabled()
          #if os(iOS)
          if CodeScanner.available {
            Button { scanning = true } label: { Label(model.word("scan"), systemImage: "qrcode.viewfinder") }.buttonStyle(.bordered)
          }
          #endif
        }
        if failed { Text(model.local("genesis.mismatch")).foregroundStyle(SecretsBadge.badText) }
      } else {
        // the new device: its QR and its code, for the enrolled one
        if let qr { PairQR(text: qr, points: 200, frameName: "device-qr", label: model.word("qr")) }
        if let offered { Text(TypedCode.grouped(offered)).font(.title3.monospaced()).textSelection(.enabled) }
        if offered != nil, let pub = model.device.pub {
          Text(Genesis.shortFingerprint(Bytes.hex(Bytes.sha256((try? Bytes.unb64u(pub)) ?? Data())))).font(.callout.monospaced())
            .foregroundStyle(SecretsBadge.quietText)
        }
      }
    }
    .sheetWidth(500)
    .task {
      guard !model.canApprove else { return }
      qr = try? model.deviceQR()
      offered = await model.offerThisDevice()
      // the pins come back from the enrolled device once it signed
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3))
        if await model.takePins() { close(); return }
      }
    }
    #if os(iOS)
    .sheet(isPresented: $scanning) {
      CodeScanner { text in
        scanning = false
        if let k = CirclesModel.parseDeviceQR(text) { found = (k.pub, k.agree, nil) } else { failed = true }
      }
    }
    #endif
  }

  private func act() {
    failed = false
    Task {
      if let f = found {
        if await model.addApprover(pub: f.pub, agreementPub: f.agree, name: name) {
          if let s = f.secret { await model.sendPins(secret: s) }
          close()
        } else { failed = true }
      } else if let k = await model.takePending(code: typed) {
        found = (k.pub, k.agree, k.secret)
      } else {
        failed = true
      }
    }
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
      TextField(model.word("typeCode"), text: $code).textFieldStyle(.roundedBorder).font(.body.monospaced()).autocorrectionDisabled()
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

/// "New recovery code" (spec §8.2): the current code typed; the new one shown once and typed back. The old code keeps
/// working for the 24 hours the rotation waits, so a mistyped copy can still be rotated again.
struct RotateRecoverySheet: View {
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var current = ""
  @State private var shown: String?
  @State private var typedBack: String?
  @State private var problem: String?
  @State private var working = false

  var body: some View {
    SecretsSheet(title: model.word("newRecoveryCode"), width: 500, action: action, canAct: canAct, act: act, closeTitle: model.word("cancel"), close: close) {
      if let shown, typedBack == nil {
        ContourIntro(text: model.word("recoveryShown"))
        Text(TypedCode.grouped(shown)).font(.title3.monospaced()).textSelection(.enabled).contrastProbe("recovery code")
      } else if shown != nil {
        ContourIntro(text: model.word("recoveryTypeBack"))
        TextField(model.word("typeCode"), text: Binding(get: { typedBack ?? "" }, set: { typedBack = $0; problem = nil }))
          .textFieldStyle(.roundedBorder).font(.body.monospaced()).autocorrectionDisabled()
      } else {
        ContourIntro(text: model.word("recoveryCode"))
        TextField(model.word("typeCode"), text: $current).textFieldStyle(.roundedBorder).font(.body.monospaced()).autocorrectionDisabled()
      }
      if working { ProgressView().controlSize(.small) }
      if let problem { Text(problem).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
    }
    .sheetWidth(500)
  }

  private var action: String { shown != nil && typedBack == nil ? model.word("done") : model.word("confirm") }

  private var canAct: Bool {
    if working { return false }
    if shown == nil { return !current.isEmpty }
    return typedBack.map { !$0.isEmpty } ?? true
  }

  private func act() {
    if let shown {
      guard let back = typedBack else { typedBack = ""; return }
      if (try? TypedCode.decode(back)) == (try? TypedCode.decode(shown)) { close() } else { problem = model.local("genesis.mismatch"); typedBack = "" }
      return
    }
    working = true
    Task {
      shown = await model.rotateRecovery(current: current)
      if shown == nil { problem = model.notice?.text }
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
    let f = Self.day.string(from: from), t = Self.day.string(from: to)
    Task {
      await model.addTrip(from: f, to: t, country: country, city: city, contours: [])
      close()
    }
  }

  static let day: DateFormatter = {
    let d = DateFormatter()
    d.calendar = Calendar(identifier: .gregorian); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = "yyyy-MM-dd"
    return d
  }()
}
