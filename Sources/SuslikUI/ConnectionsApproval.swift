import SwiftUI
import SuslikKit

// feature: connect.list, connect.proposals
/// The approval sheet of a connector proposed for him (SuslikKit ConnectorApproval.swift, spec §5): what it fetches,
/// from where, how often, what it stores and what it needs, all in the server's words built from the definition (never
/// the assistant's), the definition and its script one click away, the token it needs in a secure field, and Approve
/// (signed with this Mac's key, after Touch ID or the password, like Settings ▸ Secrets) or Reject. The token goes
/// inside the signed change once and is emptied first; it never passes through the chat.
///
/// Built from the shared pieces like every Connections sheet (SecretsSheet, SecretsBadge; ConnectionsGuardTests).
public struct ConnectorApprovalSheet: View {
  @State private var flow: ConnectorApproval
  let close: () -> Void
  @State private var token = SecretEntry()
  @State private var macCode = ""
  @State private var shown: Shown?
  @State private var rejecting = false

  /// What is open under the summary.
  enum Shown: Hashable { case definition, script, code, samples }

  public init(id: String, model: ConnectionsModel, close: @escaping () -> Void) {
    let demo = model.backend is DemoBackend
    let changes = ConnectorChanges(secrets: SecretsModel(backend: model.backend, signer: demo ? DemoSigner.shared : MacKeySigner()),
                                   demoSetUpCode: demo ? DemoSecrets.code : nil)
    _flow = State(initialValue: ConnectorApproval(id: id, connections: model, changes: changes))
    self.close = close
  }

  /// For pictures and tests: a flow already read.
  init(flow: ConnectorApproval, shown: Shown? = nil, close: @escaping () -> Void = {}) {
    _flow = State(initialValue: flow)
    _shown = State(initialValue: shown)
    self.close = close
  }

  private var setUp: Bool { flow.changes.step == .setUpMac }
  private var pending: ConnectorProposal.Pending? { flow.connections.list?.more?.proposal(flow.id) }
  private var title: String { flow.proposal?.title ?? pending?.title ?? flow.id }

  public var body: some View {
    let addon = flow.proposal?.addon != nil || pending?.addon == true
    SecretsSheet(title: setUp ? String(localized: "Set Up This Mac")
                   : pending?.state == .update ? String(localized: "Approve the Update to \(title)?")
                   : addon ? Self.addonTitle(title) : String(localized: "Approve the \(title) Connector?"),
                 width: 540, action: setUp ? String(localized: "Set Up") : String(localized: "Approve"),
                 canAct: setUp ? macCode.filter(\.isNumber).count == 6 && !flow.changes.working : flow.canApprove(token: token.value),
                 act: setUp ? setUpMac : approve, close: finish,
                 back: setUp || flow.proposal == nil ? nil : (String(localized: "Reject…"), { rejecting = true })) {
      if setUp {
        MacSetUpStep(intro: String(localized: "Approving a connector changes your server, which only a Mac you set up can do. Set this one up once: type the 6-digit code from your authenticator app."),
                     code: $macCode, working: flow.changes.working, problem: flow.changes.problem.map(Self.words))
      } else if let p = flow.proposal, let a = p.addon {
        // feature: connect.list
        // An add-on (ConnectionsAddons.swift): what it would do, then what the server checked; Approve only once it passed.
        addonPart(p, a)
        working
      } else if let p = flow.proposal {
        Text(pending?.state == .update
             ? String(localized: "Suslik proposed a change to this connector. The version running now stays until you approve this one.")
             : String(localized: "Suslik drafted this connector for a service that is not in the catalog. It runs on your server, in a sandbox that reaches only the addresses below, and only once you approve it."))
          .fixedSize(horizontal: false, vertical: true).contrastProbe("approval intro")
        ConnectorSummaryView(summary: p.summary, probe: "approval")
        if let f = p.tokenField { tokenField(f) }
        HStack(spacing: 8) {
          Button(shown == .definition ? String(localized: "Hide Definition") : String(localized: "View Definition")) {
            shown = shown == .definition ? nil : .definition
          }
          if p.transform != nil {
            Button(shown == .script ? String(localized: "Hide Script") : String(localized: "View Script")) { shown = shown == .script ? nil : .script }
          }
          Spacer()
        }
        if let shown {
          GroupBox {
            ScrollView {
              Text(verbatim: shown == .script ? (p.transform ?? "") : p.definition).font(.caption.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(4)
            }
            .frame(height: 180)
          }
        }
        working
      } else if let e = flow.loadProblem {
        Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).contrastProbe("approval load problem")
      } else {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(SecretsBadge.quietText) }.font(.callout)
      }
    }
    .task { if flow.proposal == nil { await flow.load() } }
    // An add-on still being checked: read again every few seconds until the server says how it went.
    .task(id: flow.proposal?.addon?.checking) { if flow.proposal?.addon?.checking == true { await flow.watchProof() } }
    .confirmationDialog(Text("Reject \(title)?"), isPresented: $rejecting) {
      Button("Reject", role: .destructive) { Task { if await flow.reject() { finish() } } }
    } message: {
      Text("Nothing of it ran. Suslik can propose it again when you ask.")
    }
    // The token (and a change waiting for this Mac to be set up) does not outlive the sheet.
    .onDisappear { token.clear(); macCode = ""; flow.changes.close() }
  }

  /// An add-on's title: its name on the Mac; on the iPhone, whose bar cut "Approve the G…", without it (the first line
  /// names it).
  static func addonTitle(_ title: String) -> String {
    #if os(iOS)
    String(localized: "Approve Add-on")
    #else
    String(localized: "Approve the \(title) Add-on?")
    #endif
  }

  /// Approving or rejecting under way, and what refused it.
  @ViewBuilder private var working: some View {
    if flow.changes.working || flow.rejecting {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(flow.rejecting ? String(localized: "Rejecting…") : String(localized: "Approving…")).foregroundStyle(SecretsBadge.quietText)
      }
      .font(.callout)
    }
    if let e = flow.changes.problem ?? flow.rejectProblem.map(ConnectorChanges.Problem.refused) {
      Text(Self.words(e)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .contrastProbe("approval problem")
    }
  }

  /// An add-on's sheet: what changes (an update), what it reads, writes, when it runs, what it can reach and hold, the
  /// token it needs, what it can't do, what the server checked, then its code and the sample data its trial used.
  @ViewBuilder private func addonPart(_ p: ConnectorProposal, _ a: AddonReview) -> some View {
    Text(pending?.state == .update
         ? String(localized: "Suslik changed this add-on. The version running now stays until you approve this one.")
         : String(localized: "Suslik wrote the add-on “\(p.title)” in a chat. Nothing of it runs until you approve it."))
      .fixedSize(horizontal: false, vertical: true).contrastProbe("approval intro")
    AddonFacts(parts: [(String(localized: "What changes"), a.changes), (String(localized: "Reads"), a.reads), (String(localized: "Writes"), a.writes),
                       (String(localized: "When"), a.when.isEmpty ? [] : [a.when]), (String(localized: "Can reach"), a.reach),
                       (String(localized: "Keys"), a.gets)], probe: "approval addon")
    if let f = p.tokenField { tokenField(f) }
    Text(a.cant.isEmpty ? AddonFacts.sealedOff : a.cant).font(.callout).foregroundStyle(SecretsBadge.quietText)
      .fixedSize(horizontal: false, vertical: true).contrastProbe("approval cant")
    if a.recipe == nil || a.proof != nil { Divider() }
    AddonCheck(review: a)
    let code = a.codeChanges ?? a.code
    if code != nil || !a.samples.isEmpty {
      HStack(spacing: 8) {
        if code != nil {
          Button(shown == .code ? String(localized: "Hide Code") : a.codeChanges != nil ? String(localized: "View Code Changes") : String(localized: "View Code")) {
            shown = shown == .code ? nil : .code
          }
        }
        if !a.samples.isEmpty {
          Button(shown == .samples ? String(localized: "Hide Sample Data") : String(localized: "View Sample Data")) { shown = shown == .samples ? nil : .samples }
        }
        Spacer()
      }
      if shown == .code, let code {
        GroupBox {
          ScrollView([.vertical, .horizontal]) {
            Group {
              if a.codeChanges != nil { Text(DiffSheet.colored(code)) } else { Text(verbatim: code) }
            }
            .font(.caption.monospaced()).textSelection(.enabled).fixedSize().padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(height: 220)
        }
      } else if shown == .samples {
        GroupBox {
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(a.samples, id: \.name) { sample in
                Text(verbatim: sample.name).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
                Text(verbatim: sample.text).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
          }
          .frame(height: 180)
        }
      }
    }
  }

  /// The token its sign-in needs: typed here, never in the chat.
  @ViewBuilder private func tokenField(_ f: MoreConnector.Field) -> some View {
    let verdict = f.check(token.value)
    let wrong = verdict == .mismatch || verdict == .unusable
    VStack(alignment: .leading, spacing: 4) {
      Text(f.label).font(.callout).contrastProbe("approval token label")
      SecureField(text: $token.value, prompt: Text(f.placeholder.isEmpty ? f.label : f.placeholder)) { Text(f.label) }
        .textContentType(nil).textFieldStyle(.roundedBorder).autocorrectionDisabled()
      Text(wrong ? (f.hint.isEmpty ? String(localized: "This does not look right.") : f.hint)
           : String(localized: "Sent once, sealed on your server, never shown again and never given to the assistant."))
        .font(.caption).foregroundStyle(wrong ? SecretsBadge.warnText : SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        .contrastProbe("approval token hint")
    }
  }

  private func approve() {
    // Sent once and emptied first: a refusal means typing it again, never a copy kept here.
    let t = token.value
    token.clear()
    Task { if await flow.approve(token: t) { finish() } }
  }

  private func setUpMac() {
    let code = macCode.filter(\.isNumber)
    macCode = ""
    Task { if await flow.setUpMac(code: code, name: Platform.deviceName) { finish() } }
  }

  private func finish() {
    token.clear()
    close()
  }

  static func words(_ p: ConnectorChanges.Problem) -> String {
    switch p {
    case .notConfirmed: String(localized: "Not changed: it was not confirmed. Try again.")
    case .stale(let m), .signAgain(let m): m
    case .refused(let m): m.isEmpty ? String(localized: "Your server did not take it. Try again.") : KeyNames.words(in: m)
    }
  }
}

/// What a connector does, in the server's words, part by part (Fetches, From, How often, Stores, Needs, Script): the
/// approval sheet's and his own connector's sheet's.
struct ConnectorSummaryView: View {
  let summary: ConnectorSummary
  var probe: String

  var body: some View {
    let s = summary
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
      if !s.lines.isEmpty { part(String(localized: "What it does"), s.lines) }
      if !s.fetches.isEmpty { part(String(localized: "Fetches"), s.fetches) }
      if !s.domains.isEmpty { part(String(localized: "From"), s.domains) }
      if !s.every.isEmpty { part(String(localized: "How often"), [s.every]) }
      if !s.stores.isEmpty { part(String(localized: "Stores"), s.stores) }
      if s.lines.isEmpty {
        part(String(localized: "Needs"), s.needs.isEmpty ? [String(localized: "Nothing: no sign-in and no key.")] : s.needs)
      }
      if let n = s.scriptLines {
        part(String(localized: "Script"), [String(localized: "Includes a script of \(n) lines, run only in the sandbox.")])
      }
    }
  }

  private func part(_ title: String, _ lines: [String]) -> some View {
    GridRow {
      Text(title).font(.callout).foregroundStyle(SecretsBadge.quietText).gridColumnAlignment(.leading).contrastProbe("\(probe) \(title)")
      VStack(alignment: .leading, spacing: 3) {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
          Text(l).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// Setting this Mac up for signed changes, with his authenticator's 6-digit code: the step a connector's approval,
/// turning one on and deleting one go through once.
struct MacSetUpStep: View {
  let intro: String
  @Binding var code: String
  let working: Bool
  let problem: String?

  var body: some View {
    Text(intro).fixedSize(horizontal: false, vertical: true).contrastProbe("set up intro")
    TextField("Authenticator code", text: $code).textFieldStyle(.roundedBorder).font(.title3.monospacedDigit())
      .textContentType(.oneTimeCode).autocorrectionDisabled()
    if working { ProgressView().controlSize(.small) }
    if let problem { Text(problem).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
  }
}
