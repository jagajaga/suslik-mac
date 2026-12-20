import CirclesCore
import Foundation
import Observation

/// His own words on an ask while he writes them (spec §8.3): the whole answer, or one sentence under the drafted one.
/// The server may draft the card again at any moment, and an answer may come back: his text stays through both (OwnTexts),
/// and nothing is signed over a card he has not had before him, with his text checked against it.
@MainActor @Observable
public final class OwnAnswer {
  /// He came for "Add a sentence"; without a drafted answer to put it under, his text is the whole answer (`asSentence`).
  public let sentence: Bool
  public var text: String {
    didSet {
      if text != checked { checked = nil; verdict = nil }
      if keeps { model.keepOwnText(text, ask: opened.ask, sentence: sentence) }
    }
  }
  /// The text draft-check has or had, exactly as he signed it.
  public private(set) var checked: String?
  public private(set) var verdict: CirclesModel.Verdict?
  public private(set) var working = false
  /// Why the last tap did not send.
  public private(set) var notSent: String?
  /// A held verdict has its own screen, with why it held, before anything is signed (spec §8.3, `second: true`).
  public private(set) var confirmingHeld = false
  /// The card says something new since he read it, and his text is not checked against that yet.
  public private(set) var changed = false
  /// The server's own form of his text, shown in the field: his next tap signs it as it is.
  private var proposed: String?
  private let model: CirclesModel
  private let opened: AskCard
  /// The card he has before him.
  private var seen: AskCard
  private let keeps: Bool
  @ObservationIgnored var every: Duration = .seconds(1)

  /// [keeps]: his text stays on this device until the answer has gone out (not for the pictures' typed ones). [held]:
  /// the card's Send was held by draft-check, on exactly this text with this verdict: the held screen opens at once,
  /// saying why, and its Cancel goes to the editor with that text in it.
  public init(_ model: CirclesModel, card: AskCard, sentence: Bool, keeps: Bool = true, held: (text: String, verdict: CirclesModel.Verdict)? = nil) {
    self.model = model
    self.sentence = sentence
    self.keeps = keeps
    (opened, seen) = (card, model.current(card))
    if let held, held.verdict.held, !sentence {
      text = held.text
      checked = held.text
      verdict = held.verdict
      confirmingHeld = true
      return
    }
    // his kept text, else the answer the card shows (what Suslik wrote, else the template's): never an empty field to
    // write from scratch while there is one; a sentence starts empty
    let kept = keeps ? model.ownText(card.ask, sentence: sentence) ?? model.ownText(card.ask, sentence: !sentence) : nil
    text = kept ?? (sentence ? "" : model.current(card).editStart)
  }

  /// The ask's card as it is now.
  public var card: AskCard { model.current(opened) }
  /// A sentence needs the drafted answer it goes under, and that one's days checked.
  public var asSentence: Bool { sentence && card.body != nil && card.draftMayGo }
  /// What will go out once he sends: his own words, or the answer as drafted with his checked sentence under it; the
  /// same texts the decision signs.
  public var shown: (text: String, preview: String)? { checked.flatMap { try? card.texts(asSentence ? .sentence($0) : .owner($0)) } }
  public var canAct: Bool {
    !working && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (checked == nil || (verdict != nil && verdict?.cls != "failed"))
  }
  /// Why the card he opened is not the one before him now.
  public var changedLine: String? { changed ? model.word(sentence && !asSentence ? "own.noDraft" : "own.changed") : nil }

  /// The card was drawn again: one that says the same goes on as it was; any other is read first, and his text, which
  /// stays, is checked again. → whether there is something new to read.
  @discardableResult
  public func look() -> Bool {
    let now = card
    guard now.cardSHA256 != seen.cardSHA256 else { return false }
    defer { seen = now }
    if now.saysTheSame(as: seen) { return false }
    (changed, checked, verdict, proposed, confirmingHeld, notSent) = (true, nil, nil, nil, false, nil)
    return true
  }

  /// His tap: Review first, Send once the verdict is there; a held answer's Send asks on its own screen. → whether his
  /// answer is on its way.
  public func act() async -> Bool {
    guard !look(), canAct else { return false }
    working = true
    notSent = nil
    defer { working = false }
    guard let body = checked else { await review(); return false }
    guard let v = verdict, v.cls != "failed" else { return false }
    // held: never in this tap; its own screen says why, and only its "Send anyway" confirms
    if v.held { confirmingHeld = true; return false }
    return await send(body, v, nil)
  }

  /// "Send anyway" on the held screen.
  public func confirm(_ c: CirclesModel.HeldConfirmation) async -> Bool {
    guard !look(), !working, confirmingHeld, let body = checked, let v = verdict else { return false }
    working = true
    defer { working = false }
    return await send(body, v, c)
  }

  public func backToEditor() { confirmingHeld = false }

  private func send(_ body: String, _ v: CirclesModel.Verdict, _ c: CirclesModel.HeldConfirmation?) async -> Bool {
    if await model.sendOwner(seen, body: body, verdict: v, confirmation: c, sentence: asSentence) { return true }
    let why = model.notice?.text
    look()
    notSent = why
    return false
  }

  private func review() async {
    // the field holds exactly what he signs before the signature is asked for
    let form = text == proposed ? text : CirclesModel.ownerForm(text)
    text = form
    // under the drafted answer the two together may be too long, which the check of the sentence alone never sees
    if asSentence, card.tooLong(with: form) { notSent = model.word("body.long"); return }
    let body: String
    // in the language of what Suslik wrote, which the field starts with, else the asker's
    switch await model.checkOwnerBody(card, text: form, lang: asSentence ? card.lang : card.editLang) {
    case .checking(let t): body = t
    case .proposed(let t):
      text = t
      proposed = t
      notSent = model.word("body.proposed")
      return
    case .refused(let why): notSent = why; return
    case .failed: notSent = model.notice?.text; return
    }
    // another card came while he confirmed: he reads that one first
    guard !look() else { return }
    checked = body
    changed = false
    for _ in 0..<20 where verdict == nil {
      let v = await model.verdict(card, body: body)
      // he typed on while it was checked, or the card changed: a verdict about the old text never sits beside the new one
      guard !look(), checked == body else { return }
      verdict = v
      if v == nil { try? await Task.sleep(for: every) }
    }
  }
}
