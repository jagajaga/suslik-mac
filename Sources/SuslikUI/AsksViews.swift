import CirclesCore
import SwiftUI
import SuslikKit

// feature: asks.list, asks.decide, asks.dismiss, asks.digest, asks.undo, asks.release_hold
/// Questions (spec §8.5, §15.1; design 07, 07b, as Android's #65), on the Mac (a section beside Inbox) and the iPhone
/// (pushed from the menu): the approver banners, one line on what this tab is (only while every question shows what
/// Suslik wrote and nothing goes by itself), what Suslik worked out (a trip it found, who is told, "Not right?"), then
/// one card per question: "Dana asks" over their words, what Suslik wrote under where it came from, and Send, Edit,
/// Decline. There is no digest block here (no counts, no "Send N ready", no calendar sorting); under the questions
/// stand the calendar changes he has not seen ("Seen all", which an automatic answer waits for) and today's automatic
/// answers. Every card was checked on this device (AskCard); one that failed says so and offers only Decline. The server writes every word but the app-local ones of spec §15.2
/// (LocalWords). Built from the Memory page's pieces (MemoryRows, MemoryRow, GraphCard, the standard sheet): no style
/// of its own.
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
      AnswerNeedRows(model: model) { sheet = .need($0) }
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad), icon: n.offline ? "icloud.slash" : "info.circle") }
      StoppedCard(model: model)
      NarrowRows(model: model)
      if model.asksAnswer == nil {
        if model.notSetUp { EmptyView() } else if model.asksFresh.problem != nil { LoadProblemView(freshness: model.asksFresh) } else { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
      } else {
        // design 07: one line on what this tab is, only while it is true of every card on it
        if model.showsIntro { ContourIntro(text: model.word("asks.intro")).contrastProbe("asks intro") }
        // the phones to confirm, on top: what they asked waits for the confirm (suslik#259)
        ForEach(model.phonesToConfirm) { t in PhoneToConfirmCard(model: model, todo: t) { sheet = .confirm($0) } }
        ForEach(model.foundTrips) { t in FoundTripCard(model: model, trip: t) }
        if model.openCards.isEmpty, model.declinedCards.isEmpty {
          ContourIntro(text: model.asksAnswer?["empty"]?.string ?? "")
        }
        ForEach(model.batches, id: \.person) { batch in
          // a person's asks together; each card names them, as their verified name
          VStack(alignment: .leading, spacing: 10) {
            ForEach(batch.cards) { c in AskCardView(model: model, card: c, open: { sheet = $0 }) }
          }
        }
        ForEach(model.declinedCards) { c in DeclinedCardView(model: model, card: c, open: { sheet = $0 }) }
        // the calendar changes he has not seen ("Seen all") and a quote whose permission lapsed: an automatic answer
        // falls back while changes wait unseen, so they are cleared here (a calendar's sorting is in Settings)
        if model.refusedQuestions > 0 {
          ContourNotice(notice: .init(text: model.word("digest.unverified"), bad: true))
        }
        ForEach(model.changeQuestions) { q in DigestQuestionCard(model: model, question: q) }
        ForEach(Array((model.asksAnswer?["collapsed"]?.array ?? []).enumerated()), id: \.offset) { _, c in
          MemoryRows([Line(id: c["person"]?.string ?? "")]) { _ in
            MemoryRow(symbol: "rectangle.stack", tint: MemoryRow.grey, title: ServerLine.filled(c, ["person": model.personName(c["person"]?.string ?? "")]) ?? "", probe: "asks collapsed")
          }
        }
        AutoSummaryCard(model: model)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task { await model.loadAsksPlace() }
    .task(id: model.nextExpiry) { await model.recheckAtExpiry() }
    // the captures' held answer: Edit on the sofa card, the answer typed, checked, and its confirmation
    .task(id: model.openCards.count) {
      if CirclesCapture.heldText != nil, sheet == nil, let c = model.openCards.first(where: { $0.parts.first?.intent == "other" }) {
        sheet = .edit(c, sentence: false)
      }
      if sheet == nil, CirclesCapture.sheet == .edit, let c = model.openCards.first(where: \.showsSuggestion) { sheet = .edit(c, sentence: false) }
      if sheet == nil, let s = CirclesCapture.sheet, s != .edit {
        let kind: AskCard.Proposal.Kind = s == .partial ? .partial : .refusal
        for c in model.openCards where sheet == nil {
          if s.typed != nil, c.ready { sheet = .edit(c, sentence: false) } else if s.typed == nil, let p = model.proposal(c, kind) { sheet = .proposal(c, p) }
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: CirclesCapture.done)) { _ in sheet = nil }
    .sheet(item: $sheet) { s in
      switch s {
      case .edit(let c, let sentence): EditAnswerSheet(model: model, card: c, sentence: sentence) { sheet = nil }
      case .held(let c, let text, let v): EditAnswerSheet(model: model, card: c, sentence: false, held: (text, v)) { sheet = nil }
      case .proposal(let c, let p): ProposalSheet(model: model, card: c, proposal: p) { sheet = nil }
      case .need(let n): AnswerNeedSheet(model: model, needs: [n]) { sheet = nil }
      case .confirm(let r): ConfirmPhoneSheet(model: model, request: r) { sheet = nil }
      }
    }
  }

  struct Line: Identifiable { let id: String }

  /// Where a card's "Goes automatically" line is, to scroll to (the iPhone's "asks-automatic-line" capture).
  public static func autoLine(_ ask: String) -> String { "auto \(ask)" }
}

/// The captures' way into a held verdict (the Mac's `--captures circles`, the iPhone's "asks-held"): an answer that
/// the demo's draft-check holds, typed into Edit and checked; `done` closes it again.
public enum CirclesCapture {
  @MainActor public static var heldText: String?
  /// An answer's own sheet opened by itself (the Mac's 88 to 90, the iPhone's "asks-partial", "asks-refusal" and
  /// "asks-refused"): the parts he can answer, the polite no, and his own words with a link in them, refused.
  public enum Sheet: String, Sendable {
    case partial = "asks-partial", refusal = "asks-refusal", refused = "asks-refused"
    /// Edit on the first card that shows what Suslik wrote: the field starting from it, and "What it used".
    case edit = "asks-edit"
    /// (a demo started with `-circles-redraws`) his own words while the ask is drawn again under them, and sent over the
    /// older card: the sheet that says the ask changed, then the card that says his answer didn't go.
    case changed = "asks-own-changed", notSent = "asks-own-not-sent"
    /// What is typed by itself into the sheet he writes his own answer in.
    var typed: String? {
      switch self {
      case .partial, .refusal, .edit: nil
      case .refused: "Here: https://example.net/trip"
      case .changed, .notSent: "Tuesday evening is better for me. I'll call you."
      }
    }
  }
  @MainActor public static var sheet: Sheet?
  /// The captures' invite step (the Mac's 87-invite, the iPhone's "circles-invite"): the person page makes a link on
  /// opening, and the iPhone's screen scrolls to its card (`inviteCard`).
  @MainActor public static var inviteFirst = false
  public static let inviteCard = "invite-card"
  public static let done = Notification.Name("circlesCaptureDone")
  /// A sheet of Settings ▸ Circles opened by itself (a CirclesSheet's name; the iPhone's "circles-sheet-<name>");
  /// "genesis": the set-up opened again, asking for the code on his paper.
  @MainActor public static var circlesSheet: String?
  /// The new recovery code's second step: the demo's current code typed by itself (a demo started with
  /// `-circles-recoverable`, whose blob that code opens).
  @MainActor public static var recoveryTyped = false
  /// Renames the demo's Health contour in Memory, so Circles shows a rename waiting for "Confirm name".
  @MainActor public static func renameHealth(_ contours: ContoursModel) async {
    await contours.load()
    guard let c = contours.contour("ct_hq4m7xke") else { return }
    await contours.rename(c, to: c.name == "Health" ? "Body and mind" : "Тело и здоровье")
  }
}

enum AskSheet: Identifiable {
  case edit(AskCard, sentence: Bool)
  /// The card's Send, held by draft-check on this text: the held screen at once, saying why.
  case held(AskCard, String, CirclesModel.Verdict)
  case proposal(AskCard, AskCard.Proposal)
  case need(AnswerNeed)
  /// "Confirm it's {person}": from a card whose phone is not confirmed, or the to-do on top.
  case confirm(ConfirmRequest)
  var id: String {
    switch self {
    case .edit(let c, let s): "edit:\(c.ask):\(s)"
    case .held(let c, _, _): "held:\(c.ask)"
    case .proposal(let c, let p): "\(p.kind.rawValue):\(c.ask)"
    case .need(let n): "need:\(n.rawValue)"
    case .confirm(let r): "confirm:\(r.id)"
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
    let lines: [(id: String, title: String, text: String?, tint: Color)] =
      (model.deskSays.map { [("desk", $0, nil, MemoryRow.amber)] } ?? [])
      + (model.banner.map { [("banner", w($0, ["date": rotationDate]), nil, MemoryRow.amber)] } ?? [])
      + (model.auditKeyLine.map { [("audit key", $0, nil, MemoryRow.amber)] } ?? [])
      + (model.headsBehind ? [("behind", w("heads.behind.title") + ". " + w("heads.behind.text", ["component": w.component("desk-core")]), nil, MemoryRow.red)] : [])
      + model.lateReaders.map { r in
        let l = model.lateLine(r)
        return ("reach \(r.id)", l.title, l.text, r.isFault ? MemoryRow.amber : SecretsBadge.quietText)
      }
    Group {
      if !lines.isEmpty {
        MemoryRows(lines.map { AsksPlace.Line(id: $0.id) }) { l in
          let x = lines.first { $0.id == l.id }!
          let again = model.lateReaders.contains { "reach \($0.id)" == l.id && !$0.isFault }
          MemoryRow(symbol: l.id == "behind" ? "exclamationmark.octagon" : again ? "clock" : "exclamationmark.triangle", tint: x.tint, title: x.title, detail: x.text,
                    probe: "circles \(l.id)")
        }
      }
    }
    .task(id: model.readersDue) { await model.lookAgainAtReaders() }
  }

  private var rotationDate: String {
    guard let r = model.ledger.state?.rotations.first(where: { !$0.cancelled && !$0.settled }) else { return "" }
    return When.ahead(Date(timeIntervalSince1970: Double(r.effectiveMs) / 1000), locale: model.wordsLocale)   // a moment to come
  }
}

/// Today's automatic answers (phase 3), opened from the digest's sealed summary: what went out without him and what came
/// back to him, a card of its own under the questions (sealed to the audit key: who got what is opened here, never kept
/// in clear by desk-core). Nothing else of the digest is on this tab (design 07).
struct AutoSummaryCard: View {
  @Bindable var model: CirclesModel

  var body: some View {
    if let s = model.autoSummary {
      GraphCard {
        VStack(alignment: .leading, spacing: 8) {
          Text(model.word("dailySummary")).font(.headline).contrastProbe("summary title")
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

/// What Suslik worked out, as information (design 07b): a trip it found in his calendar and notes, where and when
/// ("You're in Varmond, 21–27 Dec (from your calendar)."), who is told of it, and "Not right?", his word on those days.
/// It never asks "Is this a trip?".
struct FoundTripCard: View {
  @Bindable var model: CirclesModel
  let trip: CirclesModel.FoundTrip
  @State private var saying = false

  var body: some View {
    GraphCard {
      VStack(alignment: .leading, spacing: 6) {
        Text(model.word("found.title")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
        Text(model.foundLine(trip)).fixedSize(horizontal: false, vertical: true).contrastProbe("found trip")
        Text(model.foundTold(trip)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        if model.canApprove {
          Button { saying = true; Task { await model.notRight(trip); saying = false } } label: {
            Text(model.word("found.notRight")).fixedSize(horizontal: false, vertical: true)
          }
          .buttonStyle(.borderless).disabled(saying).padding(.top, 2).layoutProbe("\(trip.id) not right")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// A sealed question from the digest, in the words its signer sealed (the calendar changes he has not seen, a quote whose
/// permission lapsed): one row per thing its answer signs, and answers named by the change each signs.
struct DigestQuestionCard: View {
  @Bindable var model: CirclesModel
  let question: DigestQuestion

  var body: some View {
    GraphCard {
      VStack(alignment: .leading, spacing: 8) {
        Label { Text(question.text).fixedSize(horizontal: false, vertical: true).contrastProbe("digest question") } icon: {
          // the grey of the rows under it: the light blue read 2.7:1 on a light card, under 3:1 for a symbol
          Image(systemName: question.kind == "lapsed" ? "quote.bubble" : "calendar").foregroundStyle(SecretsBadge.quietText)
        }
        if let d = question.detail, !d.isEmpty { ContourIntro(text: d) }
        // all of each entry, never cut: "Seen all" signs exactly these
        ForEach(question.entries) { e in
          let row = model.seenRow(e)
          Label {
            VStack(alignment: .leading, spacing: 1) {
              Text(row.title).foregroundStyle(.primary).contrastProbe("seen entry")
              Text(row.detail).font(.caption).foregroundStyle(SecretsBadge.quietText)
            }
            .fixedSize(horizontal: false, vertical: true)
          } icon: {
            Image(systemName: e.kind == "removed" ? "calendar.badge.minus" : e.kind == "new" ? "calendar.badge.plus" : "calendar.badge.clock")
              .foregroundStyle(SecretsBadge.quietText)
          }
          .font(.callout).accessibilityElement(children: .combine)
        }
        if model.canApprove {
          FlowButtons(items: question.answers.map { ($0.id, model.answerLabel($0)) }) { id in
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
    ForEach(items, id: \.0) { id, label in
      Button { tap(id) } label: { Text(label).fixedSize(horizontal: false, vertical: true) }.buttonStyle(.bordered).layoutProbe("button \(id)")
    }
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

/// One question (design 07): who asks and when, "Dana asks" over their words, what Suslik wrote under where it came
/// from (or the template's text, and why nothing is written), what it leaves out, and Send, Edit, Decline. Send signs
/// exactly the text the card shows (AskCard.cardSend): what Suslik wrote as his own words, draft-checked first, or the
/// template in one tap. Decline is quiet: unsigned, nothing is sent.
struct AskCardView: View {
  @Bindable var model: CirclesModel
  let card: AskCard
  let open: (AskSheet) -> Void
  @State private var calendarAdded: CalendarAdd.Outcome?

  private var w: LocalWords { model.local }
  private var person: String { model.personName(card.person) }

  var body: some View {
    GraphCard {
      VStack(alignment: .leading, spacing: 10) {
        header
        AskedBy(model: model, card: card, person: person)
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
        actions
      }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 2) {
      AskCardHead(model: model, card: card, person: person, under: model.ago(card.receivedAt), probe: "ago")
      if card.verified && !card.deviceConfirmed {
        Text(w("risk.unconfirmed_device")).font(.footnote.weight(.semibold)).foregroundStyle(SecretsBadge.amberText)
      }
      if card.noAI { Text(w("card.no_ai", ["person": person])).font(.footnote.weight(.semibold)).foregroundStyle(SecretsBadge.quietText) }
    }
  }

  @ViewBuilder private var content: some View {
    // the answer: what Suslik wrote, or once it is answered what was signed
    let face = model.face(card)
    let answered = model.answered(card)
    if !answered, card.showsSuggestion, let s = card.suggestion, let text = s.text {
      AnswerText(model: model, person: person, text: text, preview: s.preview, probe: "suggestion", label: model.suggestionFrom(card),
                 labelTint: SecretsBadge.goodText, previewLabel: model.word("suggestion.preview"),
                 notes: (s.lang != card.lang && s.preview == nil ? [model.word("suggestion.otherLang")] : []) + model.suggestionMissing(s))
    } else {
      if let body = face.text {
        AnswerText(model: model, person: person, text: body, preview: face.preview, probe: "card body")
      } else if face.elsewhere {
        Text(model.word("answer.notHere").replacingOccurrences(of: "{device}", with: Platform.deviceKind)).font(.callout)
          .foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("answer not here")
      }
      if !answered, let why = model.suggestionState(card.suggestion) {
        Text(why).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("suggestion state")
      }
      // what Suslik wrote is the answer: the parts the template leaves out are said only under the template's text
      PartsLeftOut(model: model, parts: face.leftOut, hold: card.readyCode == "hold", person: person)
    }
    // an unconfirmed device is already said under their name; on a card that waits for its phone nothing can be sent,
    // so no line speaks of the answer's risks ("first answered question" read as if it had been answered)
    ForEach(Array(face.risks.filter { !card.awaitsConfirm && !(card.verified && !card.deviceConfirmed && $0.code == "unconfirmed_device") }.enumerated()), id: \.offset) { _, r in
      if let line = Self.riskLine(r, model: model, person: person) {
        Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: r.blocking ? "exclamationmark.octagon" : "info.circle") }
          .font(.callout).foregroundStyle(r.blocking ? SecretsBadge.badText : SecretsBadge.quietText)
      }
    }
    // about the template: never under what Suslik wrote, which says where it came from in its own label
    if let l = model.learnedLine(card) {
      Label { Text(l).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "wand.and.stars") }
        .font(.callout).foregroundStyle(SecretsBadge.purpleText)
    }
    if let prev = card.previous, let q = prev["question"]?.string {
      VStack(alignment: .leading, spacing: 2) {
        Text(model.word("history")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
        Text(TheirWords.clean(q)).font(.callout).italic().lineLimit(3)
        if let b = prev["body"]?.string { Text(b).font(.callout).foregroundStyle(SecretsBadge.quietText).lineLimit(3) }
      }
    }
    // Suslik's draft goes by itself at desk-core's release time unless he answers first: said plainly
    if let line = model.autoLine(card) {
      Text(line).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("auto line")
        .id(AsksPlace.autoLine(card.ask))
    }
    readyLine
  }

  /// The groups of ready codes whose line a card showing what Suslik wrote leaves out: the template's own "ready", and
  /// "write it yourself", which only a card with nothing written may say.
  private static let writtenSaysNothing: Set<String> = ["ready", "needs_answer"]

  @ViewBuilder private var readyLine: some View {
    if let d = card.decided, card.hasAnswer {
      HStack(alignment: .firstTextBaseline) {
        if let line = AskCard.decidedLine(d, locale: model.wordsLocale) {
          Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: card.answerWaits ? "hourglass" : "paperplane") }
            .font(.callout).foregroundStyle(card.answerWaits ? SecretsBadge.amberText : SecretsBadge.goodText)
        }
        addToCalendar
      }
    } else if model.decidedHere.contains(card.ask) {
      Label { Text(model.word("willSendOnline")).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "icloud.slash") }
        .font(.callout).foregroundStyle(SecretsBadge.quietText)
    } else if card.state == "changed" || card.decided?["state"]?.string == "changed" {
      Label { Text(model.word("askChanged")) } icon: { Image(systemName: "arrow.triangle.2.circlepath") }.font(.callout).foregroundStyle(SecretsBadge.amberText)
    } else {
      let written = card.showsSuggestion || card.suggestion?.state == "drafting"
      if !(written && Self.writtenSaysNothing.contains(DigestGroups.group(card.readyCode))) {
        Label { Text(model.readyLine(card)).fixedSize(horizontal: false, vertical: true) } icon: {
          Image(systemName: card.ready ? "checkmark.seal" : "hand.raised")
        }
        .font(.callout.weight(.medium)).foregroundStyle(card.ready ? SecretsBadge.goodText : SecretsBadge.quietText)
      }
      if let line = model.notSentLine(card) {
        Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.circle") }
          .font(.callout).foregroundStyle(SecretsBadge.badText).contrastProbe("own not sent")
      }
      if let line = model.waitsLine(card) {
        Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "hourglass") }
          .font(.callout).foregroundStyle(SecretsBadge.amberText)
      }
    }
  }

  // feature: asks.decide
  /// "Add to calendar" for an accepted meeting slot (spec §7.7): the device's own calendar, a title from the language
  /// pack's template (the asker's signed name and nothing of theirs), offered once the answer is on its way.
  @ViewBuilder private var addToCalendar: some View {
    if let slot = model.face(card).slot, let start = slot.slotStart.flatMap(CalendarAdd.start) {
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

  /// A risk in the language pack's words.
  static func riskLine(_ r: AskCard.Risk, model: CirclesModel, person: String) -> String? {
    model.local.risk(r.code, riskArgs(r, person: person, locale: model.wordsLocale), n: r.dates.count)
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
    if card.awaitsConfirm, !model.answered(card) { confirmActions } else { answerActions }
  }

  /// A card from a phone the verified log has not confirmed (AskCard.awaitsConfirm, whatever its ready code: a first
  /// ask is one): "Confirm it's {person}" for the phone that asked it, and Decline. Nothing else, so nothing can go to
  /// that phone: no Send, no Edit, no parts, no polite no.
  @ViewBuilder private var confirmActions: some View {
    FlowRow {
      if model.canApprove, let cred = card.askedWith {
        Button { open(.confirm(ConfirmRequest(asker: card.asker, cred: cred, sendFirst: true))) } label: {
          ContourButtonLabel(text: model.word("confirm.button").replacingOccurrences(of: "{person}", with: CirclesModel.firstName(person)), symbol: "checkmark")
            .frame(maxHeight: .infinity)
        }
        .buttonStyle(.borderedProminent).layoutProbe("\(card.ask) confirm")
      }
      // feature: asks.dismiss
      Button { Task { await model.deny([card.ask]) } } label: { ContourButtonLabel(text: model.word("suggestion.decline"), symbol: "xmark").frame(maxHeight: .infinity) }
        .buttonStyle(.bordered).disabled(!model.canApprove || model.sendingHere.contains(card.ask)).layoutProbe("\(card.ask) deny")
    }
  }

  @ViewBuilder private var answerActions: some View {
    let decided = model.answered(card)
    let can = model.canApprove && card.verified && !decided
    // nothing can be sent while a stop holds: the buttons stay where they are, greyed (the card above says why); while
    // draft-check reads what Suslik wrote, the card's buttons wait
    let stopped = model.stopped, sending = model.sendingHere.contains(card.ask)
    let send = can ? card.cardSend : nil
    let hold = model.canApprove && card.onHold, suspended = model.canSign("asker.suspend") && card.readyCode == "suspended"
    let parts = can && !stopped && !card.showsSuggestion ? model.proposal(card, .partial) : nil
    let undo = model.canApprove && card.canUndo
    // design 07: Send, Edit, Decline, always in this order, Send the card's one primary button; a hold, a suspension or
    // the parts it can answer add their own, only when the card needs one. They wrap where they don't fit (a Russian row
    // is wider than a small phone), never widening the card, and each fills its line's height, so their bezels are one.
    if !decided || undo || hold || suspended {
      FlowRow {
        if let send {
          Button { tapSend(send) } label: { ContourButtonLabel(text: model.word("suggestion.send"), symbol: "paperplane").frame(maxHeight: .infinity) }
            .buttonStyle(.borderedProminent).disabled(stopped || sending).layoutProbe("\(card.ask) send")
        }
        if can {
          Button { open(.edit(card, sentence: false)) } label: { ContourButtonLabel(text: model.word("suggestion.edit"), symbol: "square.and.pencil").frame(maxHeight: .infinity) }
            .buttonStyle(.bordered).disabled(stopped || sending).layoutProbe("\(card.ask) edit")
        }
        // feature: asks.dismiss
        if !decided {
          Button { Task { await model.deny([card.ask]) } } label: { ContourButtonLabel(text: model.word("suggestion.decline"), symbol: "xmark").frame(maxHeight: .infinity) }
            .buttonStyle(.bordered).disabled(!model.canApprove || sending).layoutProbe("\(card.ask) deny")
        }
        if hold {
          Button { Task { await model.releaseHold(card) } } label: { ContourButtonLabel(text: model.word("releaseHold"), symbol: "arrow.uturn.backward").frame(maxHeight: .infinity) }
            .buttonStyle(.bordered).layoutProbe("\(card.ask) release")
        }
        if suspended {
          Button { Task { await model.liftSuspension(card) } } label: { ContourButtonLabel(text: model.word("liftSuspension"), symbol: "arrow.uturn.backward").frame(maxHeight: .infinity) }
            .buttonStyle(.bordered).layoutProbe("\(card.ask) lift")
        }
        if let parts {
          Button { open(.proposal(card, parts)) } label: { ContourButtonLabel(text: model.word("sendPartsICan"), symbol: "paperplane").frame(maxHeight: .infinity) }
            .buttonStyle(.bordered).layoutProbe("\(card.ask) parts")
        }
        // the one thing on an answered card that can't wait
        if undo {
          Button { Task { await model.undo(card) } } label: { ContourButtonLabel(text: model.word("takeBack"), symbol: "arrow.uturn.backward").frame(maxHeight: .infinity) }
            .buttonStyle(.bordered).layoutProbe("\(card.ask) undo")
        }
      }
    }
  }

  /// Send: the template in one tap, or what Suslik wrote, checked first; a held check opens its held screen at once
  /// (as Android's afterCheck), which says why and alone sends it.
  private func tapSend(_ send: AskCard.CardSend) {
    switch send {
    case .drafted: Task { await model.send(card) }
    case .suggestion(let text):
      Task { if case .held(let v) = await model.sendSuggestion(card) { open(.held(card, text, v)) } }
    }
  }
}

/// A question card's head, the same on every card (design 07, 07b): "Dana Whitfield · Close friends" as one line that
/// wraps where it must (never a name broken in two beside a circle and a time on a small phone), and under it when the
/// question came ("12 min ago") or what became of it ("You declined").
struct AskCardHead: View {
  @Bindable var model: CirclesModel
  let card: AskCard
  let person: String
  let under: String
  /// The line under it, as measured: "\(ask) ago" or "\(ask) declined", under "\(ask) head".
  let probe: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      (Text(person).font(.headline)
        + Text(model.circleName(card.circle).map { " · \($0)" } ?? "").font(.callout).foregroundStyle(SecretsBadge.quietText))
        .fixedSize(horizontal: false, vertical: true).contrastProbe("\(card.ask) head")
      Text(under).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("\(card.ask) \(probe)")
    }
  }
}

/// "Dana asks" (design 07: their first name; "Ana asked" on a card he declined, 07b) over their words in the fixed
/// component: whose words they are, never the app speaking.
struct AskedBy: View {
  @Bindable var model: CirclesModel
  let card: AskCard
  let person: String
  var asked = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(model.word(asked ? "card.asked" : "card.asks").replacingOccurrences(of: "{person}", with: CirclesModel.firstName(person)))
        .font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText).contrastProbe("asks label")
      TheirWords(text: card.question, translations: card.translations, translationLabel: model.word("label.machineTranslation"))
    }
  }
}

/// A card he declined (design 07b): who, what they asked, and what they see now, in desk-core's words while it keeps
/// the card (`declined`: {title, line, tell_no}), else the app's. Its one action is "Tell {person} no" (the card's
/// polite no, one signed decision on its own sheet) while desk-core still takes it.
struct DeclinedCardView: View {
  @Bindable var model: CirclesModel
  let card: AskCard
  let open: (AskSheet) -> Void

  /// desk-core's word on this card while it keeps it ([key] of `declined`), else its word list's ([word]), else the
  /// app's ([local]); the person by their first name.
  private func said(_ d: Value?, _ key: String, _ word: String, _ local: String) -> String {
    let t = (d?[key]?.string).flatMap { $0.isEmpty ? nil : $0 } ?? model.word(word)
    return (t.isEmpty ? model.word(local) : t).replacingOccurrences(of: "{person}", with: CirclesModel.firstName(model.personName(card.person)))
  }

  var body: some View {
    let person = model.personName(card.person)
    let d = card.declined(now: model.now())
    GraphCard {
      VStack(alignment: .leading, spacing: 10) {
        AskCardHead(model: model, card: card, person: person, under: said(d, "title", "declined", "card.declined"), probe: "declined")
        AskedBy(model: model, card: card, person: person, asked: true)
        Text(said(d, "line", "declined.line", "card.declined.note")).font(.callout).foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("declined line")
        if d != nil, model.canApprove, !model.decidedHere.contains(card.ask), let p = model.proposal(card, .refusal) {
          Button { open(.proposal(card, p)) } label: {
            ContourButtonLabel(text: said(d, "tell_no", "tellNo", "tellNo"), symbol: "xmark").frame(maxHeight: .infinity)
          }
          .buttonStyle(.bordered).layoutProbe("\(card.ask) tell no")
        }
      }
    }
  }
}

// MARK: - sheets

/// Why a sheet's Send did not go (cancelled, refused): the sheet stays with what he wrote, and says so.
struct NotSent: View {
  let text: String?
  var body: some View {
    if let text, !text.isEmpty {
      Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.circle") }
        .font(.callout).foregroundStyle(SecretsBadge.badText).contrastProbe("not sent")
    }
  }
}

/// What goes out, exactly as it is signed: "{person} will see", the text, and under it the same answer in his language
/// when that differs (bound by preview_sha256: not a translation). The card, the proposals, the edit dialog and its held
/// confirmation all draw it here.
struct AnswerText: View {
  @Bindable var model: CirclesModel
  let person: String
  let text: String
  var preview: String?
  let probe: String
  /// What stands over the text ("Suslik wrote this from your calendar"), in [labelTint]; "Dana will see this" by default,
  /// their first name, as "Dana asks" and Edit's field call them.
  var label: String?
  var labelTint: Color?
  /// What stands over the preview; "In your language" by default.
  var previewLabel: String?
  /// Lines under the text: what the circle does not share, why it is in his language.
  var notes: [String] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label ?? model.word("askerWillSee").replacingOccurrences(of: "{person}", with: CirclesModel.firstName(person))).font(.caption.weight(.semibold))
        .foregroundStyle(labelTint ?? SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("\(probe) label")
      Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe(probe)
        // the whole width the sheet gives: under a short line above it the answer wrapped a third short
        .frame(maxWidth: .infinity, alignment: .leading)
      ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
        Text(n).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      }
      if let preview, preview != text {
        Text(previewLabel ?? model.word("label.inYourLanguage")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText).padding(.top, 4)
        Text(preview).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// "Send the parts I can answer" and "Send a polite no" (spec §8.2): the exact text and its preview, the parts left out
/// and why, then Send. A text with hidden characters says so and cannot be sent.
struct ProposalSheet: View {
  @Bindable var model: CirclesModel
  let card: AskCard
  let proposal: AskCard.Proposal
  let close: () -> Void
  @State private var sending = false
  @State private var notSent: String?

  var body: some View {
    let w = model.local, person = model.personName(card.person)
    SecretsSheet(title: model.word(proposal.kind == .partial ? "sendPartsICan" : "politeNo"), width: 520, action: model.word("send"),
                 canAct: proposal.sound && model.canApprove && !sending, act: send, closeTitle: model.word("cancel"), close: close) {
      TheirWords(text: card.question, translations: card.translations, translationLabel: model.word("label.machineTranslation"))
      AnswerText(model: model, person: person, text: proposal.text, preview: proposal.preview, probe: "proposal body")
      ForEach(Array(model.leftOutLines(proposal.leftOut).enumerated()), id: \.offset) { _, l in
        Label {
          VStack(alignment: .leading, spacing: 1) {
            Text(l.title).foregroundStyle(.primary).contrastProbe("left out")
            Text(l.detail).font(.caption).foregroundStyle(SecretsBadge.quietText)
          }
          .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "pencil.line").foregroundStyle(SecretsBadge.quietText)
        }
        .font(.callout).accessibilityElement(children: .combine)
      }
      if !proposal.sound {
        Label { Text(w("card.failed")).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "xmark.shield") }
          .foregroundStyle(SecretsBadge.badText)
      }
      NotSent(text: notSent)
    }
    .sheetWidth(520)
  }

  private func send() {
    sending = true
    notSent = nil
    Task {
      if await model.send(proposal, of: card) { close() } else { notSent = model.notice?.text }
      sending = false
    }
  }
}

/// The parts of the question the answer leaves out: a group per intent, and under it each part's asked days and why.
struct PartsLeftOut: View {
  @Bindable var model: CirclesModel
  let parts: [AskCard.Part]
  var hold = false
  let person: String

  var body: some View {
    ForEach(Array(model.leftOutGroups(parts, hold: hold, person: person).enumerated()), id: \.offset) { _, g in
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text(g.intent).fontWeight(.medium)
          ForEach(Array(g.lines.enumerated()), id: \.offset) { _, line in Text(line).contrastProbe("left out line") }
        }
        .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "pencil.line")
      }
      .font(.callout).foregroundStyle(SecretsBadge.quietText).accessibilityElement(children: .combine)
    }
  }
}

/// Edit (spec §8.3): the editor starts empty, with the draft above it for reference only; the text goes to the server's
/// canonical form and draft-check, and is sent, signed alone, once the verdict is back ("Add a sentence": the template
/// with one sentence of his own, checked the same way).
struct EditAnswerSheet: View {
  @Bindable var model: CirclesModel
  let close: () -> Void
  @State private var own: OwnAnswer
  #if os(iOS)
  @FocusState private var typing: Bool
  #endif

  /// [held]: the card's Send held by draft-check on this text, with this verdict: the held screen first.
  init(model: CirclesModel, card: AskCard, sentence: Bool, held: (String, CirclesModel.Verdict)? = nil, close: @escaping () -> Void) {
    self.model = model
    self.close = close
    _own = State(initialValue: OwnAnswer(model, card: card, sentence: sentence, keeps: CirclesCapture.sheet == nil && CirclesCapture.heldText == nil,
                                         held: held.map { (text: $0.0, verdict: $0.1) }))
  }

  var body: some View {
    // A held answer's confirmation takes the editor's place in this same dialog (its Cancel comes back to the editor):
    // its own screen, not a sheet stacked on this one, whose edges and glass showed through around it.
    let held = heldScreen
    SecretsSheet(title: held?.title ?? model.word(own.asSentence ? "addSentence" : "edit"), width: 520,
                 action: held?.action ?? model.word(own.checked == nil ? "review" : "send"),
                 canAct: held.map { $0.canAct && !own.working } ?? own.canAct, act: { if let held { held.act() } else { act() } },
                 closeTitle: model.word("cancel"), close: { if held != nil { own.backToEditor() } else { close() } }) {
      if let held { held.content } else { editor }
      NotSent(text: own.notSent)
    }
    .sheetWidth(520)
    .onAppear {
      if let typed = CirclesCapture.sheet?.typed ?? CirclesCapture.heldText, own.checked == nil { own.text = typed; act() }
    }
    .onChange(of: own.card.cardSHA256) { own.look() }
  }

  /// The held confirmation, once he has asked to send a held answer.
  private var heldScreen: HeldConfirmScreen? {
    guard own.confirmingHeld, let v = own.verdict, let shown = own.shown else { return nil }
    return HeldConfirmScreen(model: model, card: own.card, answer: shown, verdict: v) { confirmation in
      Task { if await own.confirm(confirmation) { close() } }
    }
  }

  @ViewBuilder private var editor: some View {
    if let line = own.changedLine {
      Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "arrow.triangle.2.circlepath") }
        .font(.callout).foregroundStyle(SecretsBadge.amberText).contrastProbe("own changed")
    }
    // "Add a sentence": the drafted answer it goes under, for reference
    if own.sentence, let draft = own.card.body {
      Text(model.word("draftAbove")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
      Text(draft).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
    }
    // the field's label is what its text is: the answer they will see ("Dana will see this"), never "Write my own" over
    // what Suslik wrote, which the field starts with
    if !own.sentence {
      Text(model.word("askerWillSee").replacingOccurrences(of: "{person}", with: CirclesModel.firstName(model.personName(own.card.person))))
        .font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText).contrastProbe("edit label")
    }
    // the whole field above the keyboard, not only the line he types in
    ScrollViewReader { page in
      TextField(model.word(own.asSentence ? "addSentence" : "writeOwn"), text: $own.text, axis: .vertical).lineLimit(3...10).textFieldStyle(.roundedBorder)
        .disabled(own.working)   // what is being checked is what is in the field
        .id("own")
        #if os(iOS)
        .focused($typing)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
          if typing { withAnimation { page.scrollTo("own", anchor: .bottom) } }
        }
        #endif
    }
    // what Suslik wrote it from, and what this circle does not share ("What it used")
    if !own.sentence, own.card.showsSuggestion, let s = own.card.suggestion {
      VStack(alignment: .leading, spacing: 2) {
        Text(model.word("suggestion.used")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
        Text(model.suggestionFrom(own.card)).font(.callout).fixedSize(horizontal: false, vertical: true).contrastProbe("what it used")
        ForEach(Array(model.suggestionMissing(s).enumerated()), id: \.offset) { _, m in
          Text(m).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    if let shown = own.shown {
      AnswerText(model: model, person: model.personName(own.card.person), text: shown.text, preview: shown.preview, probe: "checked body")
      if let v = own.verdict {
        Text(model.word(v.held ? "held" : v.cls == "failed" ? "checkFailed" : "noOverlap")).font(.callout)
          .foregroundStyle(v.cls == "proceed" ? SecretsBadge.quietText : SecretsBadge.badText)
      } else {
        Text(model.word("checking")).font(.callout).foregroundStyle(SecretsBadge.quietText)
      }
    }
  }

  private func act() {
    Task {
      if await own.act() { close(); return }
      // the captures go on to the held answer's own screen
      if own.verdict?.held == true, !own.confirmingHeld, CirclesCapture.heldText != nil { _ = await own.act() }
      if CirclesCapture.sheet == .changed { await model.loadAsks() }
      if CirclesCapture.sheet == .notSent, own.verdict != nil { if await own.act() == false { close() } }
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
  let answer: (text: String, preview: String)
  let verdict: CirclesModel.Verdict
  let confirm: (CirclesModel.HeldConfirmation) -> Void

  var title: String { model.word("held") }
  var action: String { model.word("confirmHeld") }
  var canAct: Bool { model.canApprove && verdict.saysWhy }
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
      let names = verdict.contours.map { model.contourName($0) }.joined(separator: ", ")
      Label { Text(model.word("touches").replacingOccurrences(of: "{contours}", with: names)).fixedSize(horizontal: false, vertical: true) } icon: {
        Image(systemName: "circle.dashed")
      }
      .foregroundStyle(SecretsBadge.badText)
    }
    // only a count came: nothing of his named, and no contour to name either; or the reason stayed sealed here
    if verdict.contours.isEmpty, verdict.hidden > 0 || !verdict.saysWhy {
      Label { Text(model.word(verdict.saysWhy ? "held.unlabelled" : "held.unreadable")).fixedSize(horizontal: false, vertical: true) } icon: {
        Image(systemName: verdict.saysWhy ? "questionmark.circle" : "lock")
      }
      .foregroundStyle(SecretsBadge.badText)
    }
    AnswerText(model: model, person: model.personName(card.person), text: answer.text, preview: answer.preview, probe: "held body").padding(.top, 4)
  }
}
