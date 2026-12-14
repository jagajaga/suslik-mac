import SwiftUI
import SuslikKit

// feature: connect.list
/// His add-ons (SuslikKit ConnectAddons.swift): Settings ▸ Connections' "Your Add-ons" (each add-on, and each one
/// proposed and waiting for his approval), the add-on's part of a connector's sheet (what it did and does next, what it
/// reads, writes, can reach and holds; Pause, Resume, Change in Chat, Roll Back and Remove) and of the approval sheet
/// (what it would do, and what the server checked before Approve may be pressed).
///
/// Built from the shared pieces only, like the rest of Connections (ConnectionsGuardTests): its rows are the shared row
/// (ConnectorRowLayout), its sheets the connector's (MoreConnectorSheet) and the approval sheet (ConnectorApprovalSheet).

/// "Your Add-ons": his add-ons, then the ones proposed and waiting for him, then "Add Your Add-on".
struct AddonsSection: View {
  let model: ConnectionsModel
  let more: MoreConnections
  @State private var sheet: MoreSheet?
  @Environment(\.openChat) private var openChat

  var body: some View {
    Section {
      if more.hasAddons {
        ForEach(more.addons) { c in AddonRow(connector: c, model: model, open: { sheet = .connector(c.id) }) }
        ForEach(more.addonProposals) { p in ConnectorProposalRow(proposal: p, model: model, open: { sheet = .proposal(p.id) }) }
      }
      if let openChat { AddonCreateRow(model: model, openChat: openChat) }
    } header: {
      Text("Your Add-ons")
    } footer: {
      Text("Add-ons are small programs Suslik writes for you in a chat. Each runs sealed off, with only what its sheet lists.")
        .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("addons footer")
    }
    .sheet(item: $sheet) { s in MoreSheetContent(sheet: s, model: model) { sheet = nil } }
    .id(ConnectionsSettings.addonsAnchor)
  }
}

// feature: addons.create_chat
/// "Add Your Add-on": the server makes a new chat in which Suslik greets him and asks what the add-on should do
/// (SuslikKit AddonChat); it opens as any chat does. The greeting is the server's. A refusal is said in plain words
/// under the row; the button waits for the answer, so a second click makes no second chat.
struct AddonCreateRow: View {
  let model: ConnectionsModel
  let openChat: (Int64) -> Void
  @State private var working = false
  @State private var problem: String?

  var body: some View {
    ConnectorRowLayout(symbol: "plus.bubble", title: String(localized: "A New Add-on"), probe: "addon create") {
      if working {
        ProgressView().controlSize(.small)
      } else {
        Button("Add Your Add-on…") { create() }
      }
    } below: {
      Text("Describe what you want in a new chat, and Suslik makes it: a new connection or a new function.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("addon create blurb")
      if let problem {
        Text(PlainText.flow(problem)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled).contrastProbe("addon create problem")
      }
    }
  }

  private func create() {
    working = true; problem = nil
    Task {
      defer { working = false }
      do { openChat(try await model.backend.createAddonChat()) }
      catch { problem = PlainReason.of(error) }
    }
  }
}

/// One add-on: its state, what it did last (or why it failed, or that it is paused) and when it runs next.
struct AddonRow: View {
  let connector: MoreConnector
  let model: ConnectionsModel
  let open: () -> Void

  var body: some View {
    let c = connector
    ConnectorRowLayout(symbol: "puzzlepiece.extension", title: c.title, badge: model.known ? Self.badge(c) : ConnectionRow.checking, probe: "addon \(c.id)") {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        if let next = c.addonTrailing() {
          Text(next).font(.caption).foregroundStyle(SecretsBadge.quietText).monospacedDigit().contrastProbe("addon \(c.id) next")
        }
        if model.working.contains(ConnectionsModel.moreKey(c.id)) {
          ProgressView().controlSize(.small)
        } else {
          Button("Details…") { open() }.disabled(!model.known)
        }
      }
    } below: {
      if !c.detail.isEmpty, !Self.sameAsBadge(c) {
        Text(PlainText.flow(c.detail)).font(.callout).foregroundStyle(c.state == .failed ? SecretsBadge.badText : SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("addon \(c.id) detail")
      }
      if let setup = c.addon?.setup, setup != c.detail {
        Text(PlainText.flow(setup)).font(.callout).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("addon \(c.id) setup")
      }
      if let e = model.errors[ConnectionsModel.moreKey(c.id)] {
        Text(e).font(.caption).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
  }

  static func badge(_ c: MoreConnector) -> (text: String, tone: SecretsBadge.Tone) {
    if c.paused { return (String(localized: "Paused"), .off) }
    return switch c.state {
    case .connected: (String(localized: "On"), .good)
    case .failed: (String(localized: "Failed"), .bad)
    case .waiting: (String(localized: "Waiting for you"), .warn)
    case .unavailable, .off: (String(localized: "Unavailable"), .off)
    }
  }

  /// The server's sentence says only what the badge says ("Paused.").
  static func sameAsBadge(_ c: MoreConnector) -> Bool {
    let d = c.detail.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".…")).lowercased()
    return d == badge(c).text.lowercased() || (c.paused && d == "paused")
  }
}

/// An add-on's part of its sheet (MoreConnectorSheet): its state, its last and next run, what it reads, writes, can
/// reach and holds, the sentence on how it is sealed off, and what he can do with it.
struct AddonDetails: View {
  let connector: MoreConnector
  let addon: Addon
  let model: ConnectionsModel
  let changes: ConnectorChanges
  let finish: () -> Void
  @Environment(\.askSuslik) private var askSuslik
  @State private var rollingBack = false
  @State private var removing = false
  /// A copy of his backup (the `backup-copy` recipe): its setup, from its `Copy` (BackupCopies.swift).
  @State private var copy: CopySetup?

  private var c: MoreConnector { connector }

  var body: some View {
    let b = copy?.copy.map { CopyPart.badge($0) }.map { (text: $0.text, tone: CopySetupPart.tone($0.tone)) } ?? AddonRow.badge(c)
    let busy = changes.working || model.working.contains(ConnectionsModel.moreKey(c.id)) || copy?.working != nil
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      SecretsBadge(text: b.text, tone: b.tone, probe: "addon badge")
      if busy { ProgressView().controlSize(.small) }
    }
    .task(id: c.id) {
      guard c.isBackupCopy, copy == nil else { return }
      let s = CopySetup(id: c.id, copy: model.list?.backupCopy(c.id), backend: model.backend, connections: model, changes: changes,
                        demo: model.backend is DemoBackend)
      copy = s
      await s.load()
    }
    .onChange(of: model.list?.backupCopy(c.id)) { _, new in copy?.update(new) }
    .onDisappear { copy?.close() }
    if let copy {
      // A copy: its place, account, last copy and the step it is at, instead of the add-on's own lines.
      CopySetupPart(setup: copy)
    } else {
      if Self.showsDetail(c, addon) {
        Text(PlainText.flow(c.detail)).font(.callout).foregroundStyle(c.state == .failed ? SecretsBadge.badText : Color.primary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("addon detail")
      }
      if let setup = addon.setup, setup != c.detail {
        Text(PlainText.flow(setup)).font(.callout).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("addon setup")
      }
      AddonFacts(parts: Self.runs(c, addon), probe: "addon runs", failing: addon.lastRun?.ok == false ? [String(localized: "Last run")] : [])
    }
    Divider()
    AddonFacts(parts: [(String(localized: "Reads"), addon.reads), (String(localized: "Writes"), addon.writes),
                       (String(localized: "When"), addon.schedule.isEmpty ? [] : [addon.schedule]), (String(localized: "Can reach"), addon.reach),
                       (String(localized: "Keys"), addon.gets)], probe: "addon")
    Text(AddonFacts.sealedOff).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      .contrastProbe("addon sealed off")
    Divider()
    buttons.disabled(busy || model.offline)
      .confirmationDialog(Text("Go back to the version before the last change?"), isPresented: $rollingBack) {
        Button("Roll Back") { send(ConnectorChanges.rollback(c), close: false) }
      } message: {
        Text("The notes it wrote stay.")
      }
      .confirmationDialog(Text("Remove \(c.title)?"), isPresented: $removing) {
        Button("Remove", role: .destructive) { send(ConnectorChanges.remove(c), close: true) }
      } message: {
        Text(Self.removeNote(c, addon, copy: copy?.copy))
      }
    if let note = copy?.copy.map({ CopyPart.removeNote($0.title) }) {
      Text(note).font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("copy remove note")
    }
    if askSuslik == nil {
      Text("To change it, tell Suslik in a chat what to change.").font(.caption).foregroundStyle(SecretsBadge.quietText)
        .fixedSize(horizontal: false, vertical: true).contrastProbe("addon change hint")
    }
    if let e = model.errors[ConnectionsModel.moreKey(c.id)] {
      Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    if let p = changes.problem {
      Text(ConnectorApprovalSheet.words(p)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
    }
  }

  /// Pause or Resume, Change in Chat, Roll Back (only with an earlier version), and Remove: on one line where they fit,
  /// else two.
  private var buttons: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { first; second; Spacer(minLength: 8); remove }
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) { first; second }
        remove
      }
      VStack(alignment: .leading, spacing: 8) { first; second; remove }
    }
  }

  @ViewBuilder private var first: some View {
    if let copy, let k = copy.copy {
      // A copy: Pause is signed (it lowers protection), Resume is not; never the add-on's own switch.
      if k.can("resume") {
        Button("Resume") { Task { await copy.resume() } }
      } else if k.can("pause") {
        Button("Pause…") { Task { await copy.pause() } }
      }
    } else if c.isBackupCopy {
      EmptyView()
    } else if c.paused {
      Button("Resume…") { send(ConnectorChanges.resume(c), close: false) }
    } else {
      Button("Pause") { Task { await model.switchOff(c.id) } }
    }
    if let askSuslik {
      Button("Change in Chat…") {
        finish()
        askSuslik(Self.changeStarter(c.title))
      }
    }
  }

  @ViewBuilder private var second: some View {
    if addon.previous != nil { Button("Roll Back…") { rollingBack = true } }
  }

  private var remove: some View { Button("Remove…", role: .destructive) { removing = true } }

  private func send(_ change: SecretChange?, close: Bool) {
    guard let change else { return }
    Task {
      if await changes.send(change) {
        await model.load()
        if close { finish() }
      }
    }
  }

  /// What Remove's question says stays: a copy's place keeps what is in it; an add-on's notes stay in the vault.
  static func removeNote(_ c: MoreConnector, _ a: Addon, copy: BackupCopy?) -> String {
    if let copy { return CopyPart.removeNote(copy.title) }
    return a.folder.map { String(localized: "The notes it wrote stay in your vault (\($0)).") } ?? String(localized: "The notes it wrote stay in your vault.")
  }

  /// What "Change in Chat" starts the new chat with.
  static func changeStarter(_ title: String) -> String { String(localized: "Change my add-on \"\(title)\": ") }

  /// Its last run (when, and what it did or why it failed) and its next (or that it is paused).
  static func runs(_ c: MoreConnector, _ a: Addon, now: Date = Date()) -> [(String, [String])] {
    var out: [(String, [String])] = []
    if let r = a.lastRun {
      let when = r.at.map { When.relative($0, now: now) }
      let what = r.ok ? r.did : r.why
      out.append((String(localized: "Last run"), [[when, what.isEmpty ? nil : what].compactMap { $0 }.joined(separator: ": ")]))
    } else {
      out.append((String(localized: "Last run"), [String(localized: "Not yet.")]))
    }
    if c.paused {
      out.append((String(localized: "Next run"), [String(localized: "Paused: it runs again once you resume it.")]))
    } else if let n = a.nextRun {
      out.append((String(localized: "Next run"), [Addon.when(n, now: now)]))
    } else if !a.schedule.isEmpty {
      out.append((String(localized: "Next run"), [a.schedule]))
    }
    return out
  }

  /// The server's sentence, unless the last run's line or the badge says it already.
  static func showsDetail(_ c: MoreConnector, _ a: Addon) -> Bool {
    let d = c.detail.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !d.isEmpty, !AddonRow.sameAsBadge(c) else { return false }
    if let r = a.lastRun, [r.did, r.why].contains(d) { return false }
    return true
  }
}

/// What an add-on does, part by part, each under its name in small capitals (Reads, Writes, When, Can reach, Keys;
/// the approval sheet's What changes and Checked): the add-on's sheet's and the approval sheet's.
struct AddonFacts: View {
  let parts: [(String, [String])]
  var probe: String
  var failing: Set<String> = []

  /// The fixed sentence on how it runs, when the server sends none.
  static var sealedOff: String {
    String(localized: "It runs sealed off: it can't see your other data, your other add-ons, the server's keys, or anyone else's data.")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
        if !part.1.isEmpty {
          VStack(alignment: .leading, spacing: 3) {
            AddonFacts.header(part.0)
            ForEach(Array(part.1.enumerated()), id: \.offset) { _, line in
              Text(line).font(.callout).foregroundStyle(failing.contains(part.0) ? SecretsBadge.badText : Color.primary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("\(probe) \(part.0)")
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  /// A part's name: small capitals, in the quiet colour.
  static func header(_ title: String) -> some View {
    Text(title.uppercased()).font(.caption.weight(.semibold)).kerning(0.4).foregroundStyle(SecretsBadge.quietText)
      .accessibilityAddTraits(.isHeader).contrastProbe("addon part \(title)")
  }
}

/// The approval sheet's Checked: the server's run of the assistant's own tests and of a trial on invented data; while
/// it runs, that it is checking; when it failed, why, and that the assistant will send a fixed version. A recipe of
/// Suslik's has no code of the assistant's to check.
struct AddonCheck: View {
  let review: AddonReview

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      AddonFacts.header(String(localized: "Checked"))
      if let p = review.proof {
        switch p.state {
        case .checking:
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Checking: Suslik is running its tests…").font(.callout).foregroundStyle(SecretsBadge.quietText).contrastProbe("addon checking")
          }
        case .passed:
          line(String(localized: "The assistant's own tests: \(p.passed) passed."))
          if !p.trial.did.isEmpty { line(String(localized: "A trial on sample data: \(p.trial.did)")) }
          if !p.trial.message.isEmpty, p.trial.message != p.trial.did {
            Text(verbatim: "“" + p.trial.message + "”").font(.callout).italic().foregroundStyle(SecretsBadge.quietText)
              .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("addon trial message")
          }
          ForEach(p.trial.files, id: \.self) { f in
            Text(verbatim: f).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("addon trial file")
          }
          if p.moreFiles > 0 { line(String(localized: "and \(p.moreFiles) more")).foregroundStyle(SecretsBadge.quietText) }
        case .failed:
          if !p.why.isEmpty {
            Text(PlainText.flow(p.why)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled).contrastProbe("addon check failed")
          }
          line(String(localized: "The assistant was told; it will send a fixed version.")).foregroundStyle(SecretsBadge.quietText)
        }
      } else if let r = review.recipe {
        line(String(localized: "Suslik's own \(r) recipe runs it (no code of the assistant's)."))
      } else {
        line(String(localized: "Not checked yet.")).foregroundStyle(SecretsBadge.quietText)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func line(_ s: String) -> some View {
    Text(s).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("addon check")
  }
}

/// A copy of his backup on its add-on's sheet (the `backup-copy` recipe): where it goes, the account, the last copy, the
/// step it is at (sign in, the check, Turn On, Copy Now) and its sentence. Signing in opens the page only once this
/// device listens for its answer (CopySetup); the Mac may paste the address instead, the iPhone can't.
struct CopySetupPart: View {
  let setup: CopySetup
  @State private var browser = SignInBrowser()
  @State private var pasting = false
  /// The address he pastes (it holds the sign-in's code): secure, sent once and emptied, emptied with the sheet.
  @State private var pasted = ""

  var body: some View {
    if let c = setup.copy, let p = setup.part(canPaste: Platform.canPasteSignIn) {
      AddonFacts(parts: Self.facts(p), probe: "copy", failing: c.state == .failed ? [String(localized: "Last copy")] : [])
        // What he pasted does not outlive the sheet, nor does the iPhone's sign-in window.
        .onDisappear { pasted = ""; pasting = false; browser.close() }
      if p.progress {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          ProgressView().controlSize(.small)
          Text(PlainText.flow(p.detail)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("copy progress")
        }
      } else if !p.detail.isEmpty {
        Text(PlainText.flow(p.detail)).font(.callout).foregroundStyle(Self.color(p.tone)).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled).contrastProbe("copy detail")
      }
      if let g = p.grant {
        Text(PlainText.flow(g)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("copy grant")
      }
      if !p.actions.isEmpty {
        HStack(spacing: 8) { ForEach(Array(p.actions.enumerated()), id: \.offset) { _, a in button(a, p) } }
          .disabled(setup.working != nil)
      }
      if let why = p.copyNowWhy {
        Text(why).font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("copy now why")
      }
      if let label = p.paste {
        if pasting {
          VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
              SecureField(text: $pasted, prompt: Text(verbatim: "http://localhost:53682/?…")) { Text(label) }.textFieldStyle(.roundedBorder)
              Button("Send") { sendPasted() }.disabled(pasted.trimmingCharacters(in: .whitespaces).isEmpty || setup.working != nil)
            }
          }
        } else {
          Button("Didn't come back? Paste the address your browser shows") { pasting = true }.buttonStyle(.borderless).font(.callout)
        }
      }
      if let n = setup.note {
        Text(n).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("copy note")
      }
      if let e = setup.problem {
        Text(PlainText.flow(e)).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          .contrastProbe("copy problem")
      }
    }
  }

  @ViewBuilder private func button(_ a: CopyPart.Action, _ p: CopyPart) -> some View {
    switch a {
    case .signIn(let title):
      Button(title) { signIn() }.buttonStyle(.borderedProminent)
    case .cancelSignIn:
      Button("Cancel Sign-In") { Task { await setup.cancelSignIn() } }
    case .turnOn:
      Button("Turn On…") { Task { await setup.turnOn() } }.buttonStyle(.borderedProminent)
    case .copyNow:
      Button("Copy Now") { Task { await setup.copyNow() } }.disabled(p.copyNowWhy != nil)
    }
  }

  private func signIn() {
    pasting = false
    let b = browser
    Task {
      await setup.signIn(open: { url in b.open(url) { Task { await setup.browserClosed() } } }, caught: { b.close() })
    }
  }

  private func sendPasted() {
    let v = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    pasted = ""
    pasting = false
    Task { await setup.send(v) }
  }

  /// Place, account and last copy, each under its name.
  static func facts(_ p: CopyPart) -> [(String, [String])] {
    [(String(localized: "Place"), [p.place].filter { !$0.isEmpty }), (String(localized: "Account"), p.account.map { [$0] } ?? []),
     (String(localized: "Last copy"), p.lastCopy.map { [$0] } ?? [])]
  }

  static func tone(_ t: CopyPart.Tone) -> SecretsBadge.Tone {
    switch t {
    case .plain: .good
    case .quiet: .off
    case .warn: .warn
    case .bad: .bad
    }
  }

  static func color(_ t: CopyPart.Tone) -> Color {
    switch t {
    case .plain: Color.primary
    case .quiet: SecretsBadge.quietText
    case .warn: SecretsBadge.warnText
    case .bad: SecretsBadge.badText
    }
  }
}
