import CirclesCore
import SwiftUI
import SuslikKit

// feature: asks.list, asks.decide, asks.dismiss, asks.digest, asks.undo, asks.release_hold
/// Asks (spec §8.5, §15.1), on the Mac (a section beside Inbox) and the iPhone (pushed from the menu): the approver
/// banner, the digest with "Send N ready" (one sheet listing every ready text and its recipient, one Send, one
/// confirmation), the digest's sealed questions, then the cards by person. Every card was checked on this device
/// (AskCard); one that failed says so and offers only Deny. The server writes every word but the app-local ones of
/// spec §15.2 (LocalWords: intents, precisions, reasons, risks, the banner, "failed verification"). Built from the
/// Memory page's pieces (MemoryRows, MemoryRow, GraphCard, the standard sheet): no style of its own.
public struct AsksPlace: View {
  @Bindable var model: CirclesModel
  @State private var sheet: AskSheet?

  public init(model: CirclesModel) { self.model = model }

  public var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      #if os(macOS)
      Text(model.asksTitle ?? "").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
        .contrastProbe("asks title")
      #endif
      CirclesBanners(model: model)
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad)) }
      if model.asksAnswer == nil {
        if model.asksFresh.problem != nil { LoadProblemView(freshness: model.asksFresh) } else { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
      } else {
        DigestCard(model: model, sendReady: { sheet = .ready })
        ForEach(model.digestQuestions) { q in DigestQuestionCard(model: model, question: q) }
        if model.openCards.isEmpty {
          ContourIntro(text: model.asksAnswer?["empty"]?.string ?? "")
        }
        ForEach(model.batches, id: \.person) { batch in
          // a person's asks together; each card names them, as their verified name
          VStack(alignment: .leading, spacing: 10) {
            ForEach(batch.cards) { c in AskCardView(model: model, card: c, open: { sheet = $0 }) }
          }
        }
        ForEach(Array((model.asksAnswer?["collapsed"]?.array ?? []).enumerated()), id: \.offset) { _, c in
          MemoryRows([Line(id: c["person"]?.string ?? "")]) { _ in
            MemoryRow(symbol: "rectangle.stack", tint: MemoryRow.grey, title: c["line"]?.string ?? "", probe: "asks collapsed")
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task { await model.loadAsksPlace() }
    // the captures' held answer: Edit on the sofa card, the answer typed, checked, and its confirmation
    .task(id: model.openCards.count) {
      if CirclesCapture.heldText != nil, sheet == nil, let c = model.openCards.first(where: { $0.parts.first?.intent == "other" }) {
        sheet = .edit(c, sentence: false)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: CirclesCapture.done)) { _ in sheet = nil }
    .sheet(item: $sheet) { s in
      switch s {
      case .ready: SendReadySheet(model: model) { sheet = nil }
      case .edit(let c, let sentence): EditAnswerSheet(model: model, card: c, sentence: sentence) { sheet = nil }
      case .adjust(let c): AdjustSheet(model: model, card: c) { sheet = nil }
      }
    }
  }

  struct Line: Identifiable { let id: String }
}

/// The captures' way into a held verdict (the Mac's `--captures circles`, the iPhone's "asks-held"): an answer that
/// the demo's draft-check holds, typed into Edit and checked; `done` closes it again.
public enum CirclesCapture {
  @MainActor public static var heldText: String?
  /// The captures' invite step (the Mac's 87-invite, the iPhone's "circles-invite"): the person page makes a link on
  /// opening, and the iPhone's screen scrolls to its card (`inviteCard`).
  @MainActor public static var inviteFirst = false
  public static let inviteCard = "invite-card"
  public static let done = Notification.Name("circlesCaptureDone")
}

enum AskSheet: Identifiable {
  case ready
  case edit(AskCard, sentence: Bool)
  case adjust(AskCard)
  var id: String {
    switch self {
    case .ready: "ready"
    case .edit(let c, let s): "edit:\(c.ask):\(s)"
    case .adjust(let c): "adjust:\(c.ask)"
    }
  }
}

// feature: logs.verify
/// The app-local banners above Asks and Settings ▸ Circles: this device's approver state, the head-behind alarm, and
/// "your change has not reached {component}".
struct CirclesBanners: View {
  @Bindable var model: CirclesModel
  var body: some View {
    let w = model.local
    let lines: [(String, String, Color)] =
      (model.banner.map { [("banner", w($0, ["date": rotationDate]), MemoryRow.amber)] } ?? [])
      + (model.headsBehind ? [("behind", w("heads.behind.title") + ". " + w("heads.behind.text", ["component": w.component("desk-core")]), MemoryRow.red)] : [])
      + model.notReached.map { ("reach \($0)", w("change.not_reached", ["component": w.component($0)]), MemoryRow.amber) }
    if !lines.isEmpty {
      MemoryRows(lines.map { AsksPlace.Line(id: $0.0) }) { l in
        let x = lines.first { $0.0 == l.id }!
        MemoryRow(symbol: l.id == "behind" ? "exclamationmark.octagon" : "exclamationmark.triangle", tint: x.2, title: x.1, probe: "circles \(l.id)")
      }
    }
  }

  private var rotationDate: String {
    guard let r = model.ledger.state?.rotations.first(where: { !$0.cancelled && !$0.settled }) else { return "" }
    return When.ahead(Date(timeIntervalSince1970: Double(r.effectiveMs) / 1000), locale: model.wordsLocale)   // a moment to come
  }
}

/// The digest: its sentence and lines, and "Send N ready" with the count of cards ready here.
struct DigestCard: View {
  @Bindable var model: CirclesModel
  let sendReady: () -> Void

  var body: some View {
    if let d = model.digest {
      let n = model.readyCards.count
      GraphCard {
        VStack(alignment: .leading, spacing: 8) {
          Text(d["title"]?.string ?? "").font(.headline).contrastProbe("digest title")
          ContourIntro(text: d["text"]?.string ?? "")
          ForEach(Array((d["lines"]?.array ?? []).enumerated()), id: \.offset) { _, l in
            Text(l["text"]?.string ?? "").font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          }
          let noDraft = model.openCards.filter { $0.readyCode == "no_draft" && $0.decided == nil && !model.decidedHere.contains($0.ask) }
          if model.canApprove, n > 0 || !noDraft.isEmpty {
            FlowRow {
              if n > 0 {
                Button(action: sendReady) {
                  Text(model.word("sendReady", n: n)).fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.borderedProminent)
              }
              // feature: asks.dismiss
              if !noDraft.isEmpty {
                Button { Task { await model.deny(noDraft.map(\.ask)) } } label: { Text(model.word("dismissNoDraft")).fixedSize(horizontal: false, vertical: true) }
                  .buttonStyle(.bordered)
              }
            }
            .padding(.top, 4)
          }
          // phase 3: what went out automatically today, and what fell back to him
          // (sealed to the audit key: who got what is opened here, never kept in clear by desk-core)
          if let s = model.autoSummary {
            Divider().padding(.vertical, 2)
            Text(model.word("dailySummary")).font(.subheadline.weight(.semibold))
            ContourIntro(text: model.word("summary.line", n: s.sentCount))
            ForEach(Array(s.sent.enumerated()), id: \.offset) { _, x in
              let who = model.personName(x.person)
              Text("\(who) · \(model.local.intent(x.intent)): \(x.body)").font(.callout)
                .fixedSize(horizontal: false, vertical: true)
              // what went, in his language, as a held card shows it: only when it differs from what went
              if let p = x.ownLanguage {
                Text(model.word("label.inYourLanguage")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
                Text(p).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
              }
            }
            // the ones that came back to him, under a label of their own (not run on from the sent ones)
            if !s.fellBack.isEmpty {
              Text(model.fellBackLabel(s)).font(.callout.weight(.medium)).padding(.top, 4)
            }
            ForEach(Array(s.fellBack.enumerated()), id: \.offset) { _, x in
              let who = model.personName(x.person)
              Text("\(who): \(model.local.reason(x.reason, person: who))").font(.callout).foregroundStyle(SecretsBadge.quietText)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
    }
  }
}

/// A sealed calendar, trip or new-event question from the digest, in the words its signer sealed, with its answers.
struct DigestQuestionCard: View {
  @Bindable var model: CirclesModel
  let question: DigestQuestion

  var body: some View {
    GraphCard {
      VStack(alignment: .leading, spacing: 8) {
        Label { Text(question.text).fixedSize(horizontal: false, vertical: true).contrastProbe("digest question") } icon: {
          Image(systemName: question.kind == "trip" ? "airplane" : "calendar").foregroundStyle(MemoryRow.blue)
        }
        if let d = question.detail, !d.isEmpty { ContourIntro(text: d) }
        if model.canApprove {
          FlowButtons(items: question.answers.map { ($0.id, $0.label) }) { id in
            if let a = question.answers.first(where: { $0.id == id }) { Task { await model.answer(question, a) } }
          }
        }
      }
    }
  }
}

/// A row of buttons that wraps on a narrow screen.
struct FlowButtons: View {
  let items: [(String, String)]
  let tap: (String) -> Void
  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { buttons }
      VStack(alignment: .leading, spacing: 8) { buttons }
    }
  }
  @ViewBuilder private var buttons: some View {
    ForEach(items, id: \.0) { id, label in Button { tap(id) } label: { Text(label).fixedSize(horizontal: false, vertical: true) }.buttonStyle(.bordered) }
  }
}

// MARK: - a card

/// Someone else's words (spec §15.1): the question as the asker signed it, in a fixed component that strips control
/// characters and caps the number of lines, with any machine translation inside it, labelled.
struct TheirWords: View {
  let text: String
  let translations: [String]
  let translationLabel: String
  var maxLines = 12

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(Self.clean(text)).italic().lineLimit(maxLines).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .contrastProbe("their words")
      ForEach(Array(translations.enumerated()), id: \.offset) { _, t in
        VStack(alignment: .leading, spacing: 2) {
          Text(translationLabel).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
          Text(Self.clean(t)).font(.callout).lineLimit(maxLines).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .leading) { Rectangle().fill(SecretsBadge.quietText.opacity(0.5)).frame(width: 3) }
  }

  /// Control, format and bidi characters taken out (a line break stays), so nothing in an outsider's words can move
  /// or hide the rest of the card.
  static func clean(_ s: String) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.filter { u in
      if u == "\n" { return true }
      if u.properties.generalCategory == .control || u.properties.generalCategory == .format { return false }
      return true
    }))
  }
}

struct AskCardView: View {
  @Bindable var model: CirclesModel
  let card: AskCard
  let open: (AskSheet) -> Void
  @State private var confirmDeny = false
  @State private var calendarAdded: CalendarAdd.Outcome?

  private var w: LocalWords { model.local }
  private var person: String { model.personName(card.person) }

  var body: some View {
    GraphCard {
      VStack(alignment: .leading, spacing: 10) {
        header
        TheirWords(text: card.question, translations: card.translations, translationLabel: model.word("label.machineTranslation"))
        switch card.check {
        case .failed:
          Label { Text(w("card.failed")).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "xmark.shield") }
            .foregroundStyle(SecretsBadge.badText).contrastProbe("card failed")
        case .update:
          Label { Text(w("card.update")).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "arrow.down.app") }
            .foregroundStyle(SecretsBadge.badText)
        case .ok:
          content
        }
        // what Remember would keep for them, read from the very leaf it signs
        if card.verified, card.hasAllDrafts, card.decided == nil, !model.decidedHere.contains(card.ask), let line = model.rememberLine(card) {
          Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "bookmark") }
            .font(.footnote).foregroundStyle(SecretsBadge.quietText).contrastProbe("remember line")
        }
        actions
      }
    }
    .confirmationDialog(answerSeen, isPresented: $confirmDeny) {
      Button(model.word("deny"), role: .destructive) { Task { await model.deny([card.ask]) } }
      if card.refusal != nil, card.verified, model.canApprove { Button(model.word("politeNo")) { Task { await model.politeNo(card) } } }
    } message: { Text(answerSeen) }
  }

  private var answerSeen: String {
    model.word("answerSeenOn").replacingOccurrences(of: "{person}", with: person)
      .replacingOccurrences(of: "{date}", with: When.monthDay(Date(timeIntervalSince1970: Double(card.expiresAt) / 1000), locale: model.wordsLocale))
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(person).font(.headline).contrastProbe("card person")
        if let c = model.circleName(card.circle) { Text(c).font(.callout).foregroundStyle(SecretsBadge.quietText) }
        Spacer(minLength: 8)
        Text(When.moment(Date(timeIntervalSince1970: Double(card.receivedAt) / 1000), locale: model.wordsLocale)).font(.callout).foregroundStyle(SecretsBadge.quietText)
          .lineLimit(1).fixedSize()
      }
      if card.verified && !card.deviceConfirmed {
        Text(w("risk.unconfirmed_device")).font(.footnote.weight(.semibold)).foregroundStyle(MemoryRow.amber)
      }
      if card.noAI { Text(w("card.no_ai", ["person": person])).font(.footnote.weight(.semibold)).foregroundStyle(SecretsBadge.quietText) }
    }
  }

  @ViewBuilder private var content: some View {
    if let body = card.body {
      VStack(alignment: .leading, spacing: 4) {
        Text(model.word("askerWillSee").replacingOccurrences(of: "{person}", with: person)).font(.caption.weight(.semibold))
          .foregroundStyle(SecretsBadge.quietText)
        Text(body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("card body")
        if let p = card.preview, p != body {
          // the same answer rendered in his language from the same values (bound by preview_sha256): not a translation
          Text(model.word("label.inYourLanguage")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText).padding(.top, 4)
          Text(p).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    ForEach(card.parts.filter { !$0.draft }, id: \.n) { p in
      Label { Text("\(w.intent(p.intent)): \(w.reason(p.reason ?? "other", person: person))").fixedSize(horizontal: false, vertical: true) } icon: {
        Image(systemName: "pencil.line")
      }
      .font(.callout).foregroundStyle(SecretsBadge.quietText)
    }
    // an unconfirmed device is already said under their name
    ForEach(Array(card.risks.filter { !(card.verified && !card.deviceConfirmed && $0.code == "unconfirmed_device") }.enumerated()), id: \.offset) { _, r in
      if let line = w.risk(r.code, Self.riskArgs(r, person: person, locale: model.wordsLocale), n: r.dates.count) {
        Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: r.blocking ? "exclamationmark.octagon" : "info.circle") }
          .font(.callout).foregroundStyle(r.blocking ? SecretsBadge.badText : SecretsBadge.quietText)
      }
    }
    if let l = card.learned?["line"]?.string {
      Label { Text(l).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "wand.and.stars") }
        .font(.callout).foregroundStyle(MemoryRow.purple)
    }
    if let prev = card.previous, let q = prev["question"]?.string {
      VStack(alignment: .leading, spacing: 2) {
        Text(model.word("history")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
        Text(TheirWords.clean(q)).font(.callout).italic().lineLimit(3)
        if let b = prev["body"]?.string { Text(b).font(.callout).foregroundStyle(SecretsBadge.quietText).lineLimit(3) }
      }
    }
    readyLine
  }

  @ViewBuilder private var readyLine: some View {
    if let d = card.decided, let raw = d["line"]?.string {
      // desk-core sends decided.<state> as written ("Will send at {time}"); the time is its slot_at, here
      let line = raw.replacingOccurrences(of: "{time}", with: d["slot_at"]?.int.map { When.time(Date(timeIntervalSince1970: Double($0) / 1000), locale: model.wordsLocale) } ?? "")
      HStack(alignment: .firstTextBaseline) {
        Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "paperplane") }.font(.callout).foregroundStyle(MemoryRow.green)
        if d["state"]?.string != "undone" { addToCalendar }
      }
    } else if model.decidedHere.contains(card.ask) {
      Label { Text(model.word("willSendOnline")).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "icloud.slash") }
        .font(.callout).foregroundStyle(SecretsBadge.quietText)
    } else if card.state == "changed" {
      Label { Text(model.word("askChanged")) } icon: { Image(systemName: "arrow.triangle.2.circlepath") }.font(.callout).foregroundStyle(MemoryRow.amber)
    } else {
      Label { Text(model.readyLine(card)).fixedSize(horizontal: false, vertical: true) } icon: {
        Image(systemName: card.ready ? "checkmark.seal" : "hand.raised")
      }
      .font(.callout.weight(.medium)).foregroundStyle(card.ready ? MemoryRow.green : SecretsBadge.quietText)
    }
  }

  // feature: asks.decide
  /// "Add to calendar" for an accepted meeting slot (spec §7.7): the device's own calendar, a title from the language
  /// pack's template (the asker's signed name and nothing of theirs), offered once the answer is on its way.
  @ViewBuilder private var addToCalendar: some View {
    if let slot = card.parts.first(where: { $0.intent == "meeting_request" && $0.slotStart != nil }), let start = slot.slotStart.flatMap(CalendarAdd.start) {
      // the language pack's words (§15.2); an older pack without them: the symbol alone, and their name as the title
      let label = w("calendar.add")
      Button {
        let title = w("calendar.title", ["person": person]).isEmpty ? person : w("calendar.title", ["person": person])
        Task { calendarAdded = await CalendarAdd.add(title: title, start: start, minutes: slot.slotMinutes ?? 60) }
      } label: {
        let symbol = calendarAdded == .added ? "calendar.badge.checkmark" : "calendar.badge.plus"
        if label.isEmpty { Image(systemName: symbol) } else { Label(label, systemImage: symbol) }
      }
      .buttonStyle(.borderless)
      .disabled(calendarAdded == .added)
      .accessibilityLabel(label.isEmpty ? person : label)
    }
  }

  /// A risk line's words: its days as the answers write theirs ("Tue 12 Jan", the year left out: they are this ask's days).
  static func riskArgs(_ r: AskCard.Risk, person: String, locale: Locale = .autoupdatingCurrent) -> [String: String] {
    let days = r.dates.compactMap(Self.day)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .autoupdatingCurrent   // as day(_:) reads them
    func f(_ d: Date) -> String { When.weekdayDay(d, calendar: cal, locale: locale) }
    return ["person": person, "from": days.first.map(f) ?? "", "to": days.last.map(f) ?? ""]
  }

  /// A card's own day (YYYY-MM-DD) as that calendar day, wherever this device is.
  static func day(_ s: String) -> Date? {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = .autoupdatingCurrent
    let p = s.split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { return nil }
    return c.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
  }

  @ViewBuilder private var actions: some View {
    let decided = card.decided != nil || model.decidedHere.contains(card.ask)
    let can = model.canApprove && card.verified && !decided && card.state != "sent"
    // the buttons wrap where they don't fit (a Russian row is wider than a small phone), never widening the card, and
    // read in one order on every line: Send, Remember, Edit, Deny, then ⋯ (never ⋯ before a button that wrapped).
    // Each fills its line's height, so the ⋯ menu's bezel is the buttons' to the pixel.
    FlowRow {
      if can, card.hasAllDrafts {
        Button { Task { await model.send(card) } } label: { ContourButtonLabel(text: model.word("send"), symbol: "paperplane").frame(maxHeight: .infinity) }
          .buttonStyle(.borderedProminent).layoutProbe("\(card.ask) send")
      }
      if can, card.hasAllDrafts, model.rememberLine(card) != nil {
        Button { Task { await model.send(card, remember: true) } } label: { ContourButtonLabel(text: model.word("remember"), symbol: "bookmark").frame(maxHeight: .infinity) }
          .buttonStyle(.bordered).layoutProbe("\(card.ask) remember")
      }
      if can {
        Button { open(.edit(card, sentence: false)) } label: { ContourButtonLabel(text: model.word("edit"), symbol: "square.and.pencil").frame(maxHeight: .infinity) }
          .buttonStyle(.bordered).layoutProbe("\(card.ask) edit")
      }
      if !decided {
        Button(role: .destructive) { confirmDeny = true } label: { ContourButtonLabel(text: model.word("deny"), symbol: "xmark").frame(maxHeight: .infinity) }
          .buttonStyle(.bordered).layoutProbe("\(card.ask) deny")
      }
      MoreMenu(model.word("more"), fillsRow: true) {
        if can, card.hasAllDrafts { Button(model.word("adjust")) { open(.adjust(card)) } }
        if can, card.body != nil { Button(model.word("addSentence")) { open(.edit(card, sentence: true)) } }
        if can, card.partial != nil { Button(model.word("sendPartsICan")) { Task { await model.send(card, partial: true) } } }
        if can, card.hasAllDrafts, model.rememberLine(card, once: true) != nil { Button(model.word("sendAtPrecisionOnce")) { Task { await model.send(card, remember: true, once: true) } } }
        if can, card.refusal != nil { Button(model.word("politeNo")) { Task { await model.politeNo(card) } } }
        if model.canApprove, card.decided?["state"]?.string == "queued" { Button(model.word("undo")) { Task { await model.undo(card) } } }
        if model.canApprove, card.readyCode == "hold" || card.parts.contains(where: { $0.reason == "hold" }) {
          Button(model.word("releaseHold")) { Task { await model.releaseHold(card) } }
        }
        if model.canSign("asker.suspend"), card.readyCode == "suspended" { Button(model.word("liftSuspension")) { Task { await model.liftSuspension(card) } } }
        Button(model.word("later")) {}
      }
      .layoutProbe("\(card.ask) more")
    }
  }
}

// MARK: - sheets

/// "Send N ready": every ready card's full text and its recipient, above one Send and one confirmation (spec §8.5:
/// never a count alone).
struct SendReadySheet: View {
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var chosen: Set<String> = []
  @State private var sending = false

  var body: some View {
    let cards = model.readyCards
    SecretsSheet(title: model.word("sendReady", n: chosen.count), width: 520, action: model.word("send"),
                 canAct: !chosen.isEmpty && !sending, act: send, closeTitle: model.word("cancel"), close: close) {
      ForEach(cards) { c in
        GraphCard {
          VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { chosen.contains(c.ask) }, set: { on in if on { chosen.insert(c.ask) } else { chosen.remove(c.ask) } })) {
              Text(model.personName(c.person)).font(.headline)
            }
            Text(c.body ?? "").fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("ready body")
            ForEach(Array(c.risks.enumerated()), id: \.offset) { _, r in
              if let line = model.local.risk(r.code, AskCardView.riskArgs(r, person: model.personName(c.person), locale: model.wordsLocale), n: r.dates.count) {
                Text(line).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        }
      }
    }
    .sheetWidth(520)
    .onAppear { chosen = Set(cards.map(\.ask)) }
  }

  private func send() {
    sending = true
    let batch = model.readyCards.filter { chosen.contains($0.ask) }
    Task {
      await model.sendReady(batch)
      sending = false
      close()
    }
  }
}

/// Edit (spec §8.3): the editor starts empty, with the draft above it for reference only; the text goes to the server's
/// canonical form and draft-check, and is sent, signed alone, once the verdict is back ("Add a sentence": the template
/// with one sentence of his own, checked the same way).
struct EditAnswerSheet: View {
  @Bindable var model: CirclesModel
  let card: AskCard
  let sentence: Bool
  let close: () -> Void
  @State private var text = ""
  @State private var checked: String?
  @State private var verdict: CirclesModel.Verdict?
  @State private var working = false
  /// A held verdict: its own screen, with why it held, before anything is signed (spec §8.3, `second: true`).
  @State private var confirmingHeld = false

  var body: some View {
    // A held answer's confirmation takes the editor's place in this same dialog (its Cancel comes back to the editor):
    // its own screen, not a sheet stacked on this one, whose edges and glass showed through around it.
    let held = heldScreen
    SecretsSheet(title: held?.title ?? model.word(sentence ? "addSentence" : "writeOwn"), width: 520, action: held?.action ?? actionTitle,
                 canAct: held?.canAct ?? canAct, act: { if let held { held.act() } else { act() } },
                 closeTitle: model.word("cancel"), close: { if held != nil { confirmingHeld = false } else { close() } }) {
      if let held { held.content } else { editor }
    }
    .sheetWidth(520)
    .onAppear { if let t = CirclesCapture.heldText, checked == nil { text = t; act() } }
  }

  /// The held confirmation, once he has asked to send a held answer.
  private var heldScreen: HeldConfirmScreen? {
    guard confirmingHeld, let body = checked, let v = verdict else { return nil }
    return HeldConfirmScreen(model: model, card: card, answer: body, verdict: v) { confirmation in
      working = true
      Task {
        await model.sendOwner(card, body: body, verdict: v, confirmation: confirmation, sentence: sentence)
        working = false
        close()
      }
    }
  }

  @ViewBuilder private var editor: some View {
    if let draft = card.body {
      Text(model.word("draftAbove")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
      Text(draft).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
    }
    TextField(model.word(sentence ? "addSentence" : "writeOwn"), text: $text, axis: .vertical).lineLimit(3...10).textFieldStyle(.roundedBorder)
      .onChange(of: text) { _, _ in checked = nil; verdict = nil }
    if let checked {
      Text(checked).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("checked body")
      if let v = verdict {
        Text(model.word(v.held ? "held" : v.cls == "failed" ? "checkFailed" : "noOverlap")).font(.callout)
          .foregroundStyle(v.cls == "proceed" ? SecretsBadge.quietText : SecretsBadge.badText)
      } else {
        Text(model.word("checking")).font(.callout).foregroundStyle(SecretsBadge.quietText)
      }
    }
  }

  private var full: String {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return sentence ? [card.body ?? "", t].joined(separator: " ") : t
  }
  private var actionTitle: String { checked == nil ? model.word("review") : model.word("send") }
  private var canAct: Bool {
    !working && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (checked == nil || (verdict != nil && verdict?.cls != "failed"))
  }

  private func act() {
    working = true
    Task {
      defer { working = false }
      if checked == nil {
        guard let body = await model.checkOwnerBody(card, text: full, lang: card.lang),
          BodyCheck.refusal(body) == nil
        else { return }
        checked = body
        for _ in 0..<20 where verdict == nil {
          verdict = await model.verdict(card, body: body)
          if verdict == nil { try? await Task.sleep(for: .seconds(1)) }
        }
        if verdict?.held == true, CirclesCapture.heldText != nil { confirmingHeld = true }
        return
      }
      guard let body = checked, let v = verdict, v.cls != "failed" else { return }
      // held: never in this tap; its own screen says why, and only its "Send anyway" confirms
      if v.held { confirmingHeld = true; return }
      await model.sendOwner(card, body: body, verdict: v, sentence: sentence)
      close()
    }
  }
}

/// A held verdict's confirmation (spec §8.3): why draft-check held his answer (the people it names, the contours it
/// touches), the answer itself, and "Send anyway", the only thing that signs `second: true`. Its parts, drawn by the
/// edit dialog in the editor's place.
@MainActor
struct HeldConfirmScreen {
  let model: CirclesModel
  let card: AskCard
  let answer: String
  let verdict: CirclesModel.Verdict
  let confirm: (CirclesModel.HeldConfirmation) -> Void

  var title: String { model.word("held") }
  var action: String { model.word("confirmHeld") }
  var canAct: Bool { model.canApprove }
  func act() { if let c = model.confirmHeld(verdict) { confirm(c) } }

  @ViewBuilder var content: some View {
    if !verdict.names.isEmpty {
      // the names under the reason, in its own column (the label's text, not a guessed indent)
      Label {
        VStack(alignment: .leading, spacing: 4) {
          Text(model.word("namesSomeone")).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
          Text(verdict.names.joined(separator: ", ")).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
      } icon: { Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(SecretsBadge.badText) }
    }
    if !verdict.contours.isEmpty {
      let names = verdict.contours.map { model.contourName($0) ?? model.local("card.unverified_name") }.joined(separator: ", ")
      Label { Text(model.word("touches").replacingOccurrences(of: "{contours}", with: names)).fixedSize(horizontal: false, vertical: true) } icon: {
        Image(systemName: "circle.dashed")
      }
      .foregroundStyle(SecretsBadge.badText)
    }
    Text(model.word("askerWillSee").replacingOccurrences(of: "{person}", with: model.personName(card.person))).font(.caption.weight(.semibold))
      .foregroundStyle(SecretsBadge.quietText).padding(.top, 4)
    Text(answer).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("held body")
  }
}

/// Adjust (spec §8.3): structured edits that keep the answer a template the sender re-renders: drop a part, a
/// coarser precision. The intents and precisions are the app's own words for those ids.
struct AdjustSheet: View {
  @Bindable var model: CirclesModel
  let card: AskCard
  let close: () -> Void
  @State private var keep: Set<Int> = []
  @State private var precision: [Int: String] = [:]

  var body: some View {
    let w = model.local
    SecretsSheet(title: model.word("adjust"), width: 480, action: model.word("send"), canAct: !keep.isEmpty, act: send,
                 closeTitle: model.word("cancel"), close: close) {
      ForEach(card.parts.filter(\.draft), id: \.n) { p in
        GraphCard {
          VStack(alignment: .leading, spacing: 6) {
            Toggle(w.intent(p.intent), isOn: Binding(get: { keep.contains(p.n) }, set: { if $0 { keep.insert(p.n) } else { keep.remove(p.n) } }))
            let options = AdjustSheet.coarser(p.intent, p.precision)
            if options.count > 1 {
              Picker(w.intent(p.intent), selection: Binding(get: { precision[p.n] ?? p.precision }, set: { precision[p.n] = $0 })) {
                ForEach(options, id: \.self) { Text(w.precision($0)).tag($0) }
              }
              .labelsHidden()
            }
          }
        }
      }
    }
    .sheetWidth(480)
    .onAppear { keep = Set(card.parts.filter(\.draft).map(\.n)) }
  }

  /// The precisions at or below [p] for [intent], coarsest first (only narrowing).
  static func coarser(_ intent: String, _ p: String) -> [String] {
    let ladder = ["availability": ["free_busy_day", "free_busy_travel_day", "segments"], "plans": ["free_busy_day", "free_busy_travel_day", "segments"],
                  "meeting_request": ["free_busy_day", "free_busy_travel_day", "segments"], "whereabouts": ["country", "city"]][intent] ?? [p]
    guard let i = ladder.firstIndex(of: p) else { return [p] }
    return Array(ladder[...i])
  }

  private func send() {
    let parts: [Value] = card.parts.filter { keep.contains($0.n) }.map { p in
      var o: [String: Value] = ["n": .int(Int64(p.n))]
      if let x = precision[p.n], x != p.precision { o["precision"] = .text(x) }
      return .object(o)
    }
    Task {
      await model.send(card, parts: parts)
      close()
    }
  }
}
