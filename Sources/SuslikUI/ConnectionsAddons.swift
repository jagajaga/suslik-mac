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

/// "Your Add-ons": his add-ons, then the ones proposed and waiting for him.
struct AddonsSection: View {
  let model: ConnectionsModel
  let more: MoreConnections
  @State private var sheet: MoreSheet?

  var body: some View {
    Section {
      ForEach(more.addons) { c in AddonRow(connector: c, model: model, open: { sheet = .connector(c.id) }) }
      ForEach(more.addonProposals) { p in ConnectorProposalRow(proposal: p, model: model, open: { sheet = .proposal(p.id) }) }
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
      if let setup = c.addon?.setup {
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

  private var c: MoreConnector { connector }

  var body: some View {
    let b = AddonRow.badge(c)
    let busy = changes.working || model.working.contains(ConnectionsModel.moreKey(c.id))
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      SecretsBadge(text: b.text, tone: b.tone, probe: "addon badge")
      if busy { ProgressView().controlSize(.small) }
    }
    if Self.showsDetail(c, addon) {
      Text(PlainText.flow(c.detail)).font(.callout).foregroundStyle(c.state == .failed ? SecretsBadge.badText : Color.primary)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("addon detail")
    }
    if let setup = addon.setup {
      Text(PlainText.flow(setup)).font(.callout).foregroundStyle(SecretsBadge.warnText).fixedSize(horizontal: false, vertical: true)
        .contrastProbe("addon setup")
    }
    AddonFacts(parts: Self.runs(c, addon), probe: "addon runs", failing: addon.lastRun?.ok == false ? [String(localized: "Last run")] : [])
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
        Text(addon.folder.map { String(localized: "The notes it wrote stay in your vault (\($0)).") } ?? String(localized: "The notes it wrote stay in your vault."))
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
    if c.paused {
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
