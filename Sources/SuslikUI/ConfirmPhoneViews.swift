import CirclesCore
import SwiftUI
import SuslikKit

// feature: askers.confirm, askers.revoke
/// Which phone "Confirm it's {person}" is about: from a question card, the to-do on top of Questions, or a device row on
/// their page. [sendFirst]: his tap was "Confirm it's {person}" on Questions, which sends that phone its first number at
/// once (the first fingerprint), as Android's does.
struct ConfirmRequest: Identifiable, Equatable {
  let asker: String
  let cred: String
  var pub: String?
  var sendFirst = false
  var id: String { "\(asker) \(cred)" }
}

/// "Confirm it's {person}" (design 13; suslik-android#79), on the Mac and the iPhone alike: who and when that phone
/// opened their invite, then three numbered steps. 1: a number on that phone's screen (sent, or "Send the number"). 2:
/// call {person} or meet, and ask which number they see; not by message, as anyone with the link could pass it on. 3:
/// tap the same number here, among three (ConfirmNumber.choices): the right one signs `asker.confirm`; a wrong one signs
/// nothing and these three are gone for good ("Send a new number"). The three are shown only on the device that sent
/// that number. "Remove this phone" is one red row at every step. Who the phone is for comes from the verified log,
/// and its key from the server only once it hashes to the key named and no other asker has it (ConfirmNumber.phone);
/// else a plain line says why and nothing is signed.
struct ConfirmPhoneSheet: View {
  @Bindable var model: CirclesModel
  let request: ConfirmRequest
  /// The Mac's sheet width (the iPhone's is the screen's); the looks tests draw it at the detail widths too.
  var width: CGFloat = 480
  let close: () -> Void
  /// A signature on its way: nothing else is offered until it is done.
  @State private var busy = false
  /// The first number is sent by itself only once: his tap on "Confirm it's {person}" was for it.
  @State private var sentFirst = false

  private var phone: ConfirmNumber.Phone? { model.confirmPhone(asker: request.asker, cred: request.cred, pub: request.pub) }
  private var person: String? { phone?.person ?? model.ledger.person(ofAsker: request.asker) }
  /// Their first name, as the steps speak of them.
  private var who: String { CirclesModel.firstName(person.map(model.personName) ?? "") }
  /// One of desk-core's words with its placeholders filled.
  private func said(_ text: String, _ args: [String: String] = [:]) -> String {
    args.reduce(text) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
  }

  var body: some View {
    SecretsSheet(title: said(model.word("confirm.button"), ["person": who]), width: width, closeTitle: model.word("done"), close: close) {
      if let p = phone { steps(p) } else { notThisPhone }
    }
    .sheetWidth(width)
    .task {
      // his tap was for the first number: sent once the log is up to date, and only when none is on that phone yet
      guard request.sendFirst, !sentFirst else { return }
      sentFirst = true
      await model.loadLogs()
      if let p = phone, model.confirmStep(p) == .send { await act { _ = await model.sendNumber(p) } }
    }
  }

  // MARK: the phone and its steps

  @ViewBuilder private func steps(_ p: ConfirmNumber.Phone) -> some View {
    let step = model.confirmStep(p)
    let todo = model.phonesToConfirm.first { $0.phone == p }
    let opened = todo?.openedAt ?? model.deviceRegistered(asker: p.asker, cred: p.credSHA256)
    // who: their name and circle, when that phone opened the invite, and what it asked that waits
    MemoryRows([AsksPlace.Line(id: "who")]) { _ in
      MemoryRow(symbol: "iphone", tint: step == .confirmed ? MemoryRow.green : step == .removed ? MemoryRow.grey : MemoryRow.amber,
                title: [model.personName(p.person), model.circleName(model.ledger.circle(of: p.person))].compactMap { $0 }.joined(separator: " · "),
                detail: [model.word("confirm.title"), opened.map(model.ago)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                probe: "confirm who")
    }
    if let t = todo, t.held > 0, step != .confirmed, let line = t.line { ContourIntro(text: line) }
    if step == .removed {
      // nothing left to do: its own line, no steps
      MemoryRows([AsksPlace.Line(id: "removed")]) { _ in
        MemoryRow(symbol: "xmark.circle", tint: MemoryRow.grey, title: said(model.word("confirm.removed"), ["person": who]), detail: said(model.word("confirm.removed.note"), ["person": who]), probe: "confirm removed")
      }
    } else {
      MemoryRows(rows(p, step).map { AsksPlace.Line(id: $0.id) }) { l in
        let r = rows(p, step).first { $0.id == l.id }!
        MemoryRow(symbol: r.symbol, tint: r.tint, title: r.title, detail: r.detail, probe: "confirm step \(r.id)")
      }
      action(p, step)
      if model.canSign("asker.revoke"), !busy, step != .confirmed {
        // the phone is not theirs: removed, and nothing it asked reaches him; one red row wherever it is offered
        removeRow(p, title: step == .choose ? said(model.word("confirm.none"), ["person": who]) : said(model.word("confirm.remove"), ["person": who]))
      }
    }
  }

  /// One numbered step: done (a tick), now (its number, filled) or later (its number, quiet).
  struct Row { let id: String; let symbol: String; let tint: Color; let title: String; let detail: String? }
  enum Ring { case done, now, later }

  private func ring(_ n: Int, _ r: Ring) -> (String, Color) {
    switch r {
    case .done: ("checkmark.circle.fill", MemoryRow.green)
    case .now: ("\(n).circle.fill", MemoryRow.amber)
    case .later: ("\(n).circle", MemoryRow.grey)
    }
  }

  private func rows(_ p: ConfirmNumber.Phone, _ step: ConfirmNumber.Step) -> [Row] {
    var out: [Row] = []
    func add(_ n: Int, _ r: Ring, _ title: String, _ detail: String? = nil) {
      let (s, t) = ring(n, r)
      out.append(Row(id: String(n), symbol: s, tint: t, title: title, detail: detail))
    }
    // 1: the number on that phone; once confirmed, that a number was sent, not that one is on its screen now
    switch step {
    case .send: add(1, .now, said(model.word("confirm.send"), ["person": who]), said(model.word("confirm.send.note"), ["person": who]))
    case .confirmed: add(1, .done, said(model.word("confirm.sent.done"), ["person": who]))
    default: add(1, .done, ConfirmNumber.sent(model.ledger, p) > 1 ? model.word("confirm.sentAgain") : model.word("confirm.sent"))
    }
    // 2: ask them, by a call or face to face
    let asking: Ring = step == .choose ? .now : step == .confirmed || step == .missed ? .done : .later
    add(2, asking, said(model.word("confirm.call"), ["person": who]), asking == .done ? nil : said(model.word("confirm.call.note"), ["person": who]))
    // 3: the same number, tapped here; after a wrong tap, or a number another device sent, a new number first
    switch step {
    case .choose: add(3, .now, said(model.word("confirm.tap"), ["person": who]))
    case .missed: add(3, .now, said(model.word("confirm.missed"), ["person": who]), said(model.word("confirm.missed.note"), ["person": who]))
    case .elsewhere: add(3, .now, said(model.word("confirm.elsewhere"), ["person": who]), said(model.word("confirm.elsewhere.note"), ["person": who]))
    case .confirmed: add(3, .done, said(model.word("confirm.done"), ["person": who]), said(model.word("confirm.done.note"), ["person": who]))
    default: add(3, .later, said(model.word("confirm.tap"), ["person": who]))
    }
    return out
  }

  /// What the step he is at asks of him: the first number, the three to tap, or a new number.
  @ViewBuilder private func action(_ p: ConfirmNumber.Phone, _ step: ConfirmNumber.Step) -> some View {
    switch step {
    case .send, .missed, .elsewhere:
      if model.canApprove {
        Button { Task { await act { _ = await model.sendNumber(p) } } } label: {
          ContourButtonLabel(text: step == .send ? model.word("confirm.sendIt") : model.word("confirm.again"), symbol: step == .send ? "paperplane" : "arrow.clockwise")
        }
        .buttonStyle(.borderedProminent).disabled(busy).layoutProbe("confirm send")
      }
    case .choose:
      if model.canApprove, let nonce = ConfirmNumber.nonce(model.ledger, p) {
        NumberChoices(numbers: model.confirmChoices(p), off: busy) { n in Task { await act { _ = await model.tapNumber(p, nonce: nonce, n) } } }
        ContourIntro(text: said(model.word("confirm.foot"), ["person": who]))
      }
    case .confirmed, .removed: EmptyView()
    }
  }

  private func removeRow(_ p: ConfirmNumber.Phone, title: String) -> some View {
    MemoryRows([AsksPlace.Line(id: "remove")], tap: { _ in Task { await act { await model.removePhone(p) } } }) { _ in
      MemoryRow(symbol: "xmark.circle", tint: MemoryRow.red, title: title, detail: said(model.word("confirm.removes"), ["person": who]), titleTone: .bad, probe: "confirm remove")
    }
    .disabled(busy)
  }

  /// The phone does not check out: the log names its key under someone else (nothing is signed for it here, not even
  /// its removal: desk-core would cut that key off for every asker that names it), or its key is not the one named
  /// (it can't be confirmed; removing it can be done here, and a new invite on their page).
  @ViewBuilder private var notThisPhone: some View {
    let taken = ConfirmNumber.taken(model.ledger, asker: request.asker, cred: request.cred)
    Label { Text(taken ? said(model.word("confirm.taken"), ["person": who]) : said(model.word("confirm.unknown"), ["person": who])).fixedSize(horizontal: false, vertical: true) } icon: {
      Image(systemName: "exclamationmark.triangle")
    }
    .foregroundStyle(SecretsBadge.amberText).contrastProbe("confirm not this phone")
    if !taken, model.canSign("asker.revoke"), !busy, model.ledger.devices(request.asker)[request.cred].map({ $0 != .revoked }) ?? false {
      MemoryRows([AsksPlace.Line(id: "remove")], tap: { _ in Task { await act { await model.revoke(asker: request.asker, credSHA256: request.cred) } } }) { _ in
        MemoryRow(symbol: "xmark.circle", tint: MemoryRow.red, title: said(model.word("confirm.remove"), ["person": who]), detail: said(model.word("confirm.removes"), ["person": who]), titleTone: .bad, probe: "confirm remove")
      }
    }
  }

  private func act(_ f: () async -> Void) async {
    guard !busy else { return }
    busy = true
    await f()
    busy = false
  }
}

/// The three numbers to tap (design 13): one row, equal cells, each six digits in two groups that never break.
struct NumberChoices: View {
  let numbers: [String]
  var off = false
  let tap: (String) -> Void

  var body: some View {
    HStack(spacing: 10) {
      ForEach(numbers, id: \.self) { n in
        Button { tap(n) } label: {
          Text(ConfirmNumber.shown(n)).font(.title3.monospacedDigit().weight(.semibold)).lineLimit(1).fixedSize()
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered).controlSize(.large).disabled(off).layoutProbe("confirm number \(n)")
        .accessibilityLabel(n.map(String.init).joined(separator: " "))
      }
    }
  }
}

/// A phone to confirm, on top of Questions (design 07; `to_confirm`, suslik#259): whose invite it opened and when,
/// desk-core's line on what it asked that waits, and "Confirm it's {person}".
struct PhoneToConfirmCard: View {
  @Bindable var model: CirclesModel
  let todo: CirclesModel.PhoneToConfirm
  let open: (ConfirmRequest) -> Void

  var body: some View {
    let p = todo.phone, person = model.personName(p.person)
    GraphCard {
      VStack(alignment: .leading, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          (Text(person).font(.headline)
            + Text(model.circleName(model.ledger.circle(of: p.person)).map { " · \($0)" } ?? "").font(.callout).foregroundStyle(SecretsBadge.quietText))
            .fixedSize(horizontal: false, vertical: true).contrastProbe("confirm todo head")
          Text([model.word("confirm.title"), todo.openedAt.map(model.ago)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("confirm todo when")
        }
        if let line = todo.line {
          Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "iphone") }
            .font(.callout).foregroundStyle(SecretsBadge.amberText).contrastProbe("confirm todo line")
        }
        if model.canApprove {
          Button { open(ConfirmRequest(asker: p.asker, cred: p.credSHA256, pub: p.credPub, sendFirst: true)) } label: {
            ContourButtonLabel(text: model.word("confirm.button").replacingOccurrences(of: "{person}", with: CirclesModel.firstName(person)), symbol: "checkmark")
          }
          .buttonStyle(.borderedProminent).layoutProbe("confirm todo \(p.asker)")
        }
      }
    }
  }
}
