import CirclesCore
import Foundation

/// What this device signed as the answer to one ask: the very text, for the card that waits and for the one that was
/// sent. The server says of a decided ask only its state, when it goes out and a line (GET /asks' `decided`), so the
/// text is known only where it was signed.
public struct SignedAnswer: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable {
    /// The draft, or the draft with his sentence under it.
    case draft
    /// "Send the parts I can answer".
    case partial
    case refusal
    /// His own words instead of the draft.
    case own
  }
  public let kind: Kind
  public let text: String
  public let preview: String
  /// The card it was signed over, and the version of its ask's undo then: another card, or a later undo, and the answer
  /// on its way may be another one, signed elsewhere.
  let card: String
  let undo: Int
  /// When it goes out, once the server said so: the same time is the same answer, whatever came after it.
  var slot: Int64?
  /// Whether the server took it. Until then it counts only while this device has it waiting.
  var taken = false
  /// When its ask is gone for good, and this with it.
  let until: Int64
}

/// What a card shows of its answer: the draft while it waits for him, what was signed once it is answered. After a polite
/// no, his own words, or an answer this device doesn't hold, nothing of the draft is left: no text, no "… will see
/// this", no risks, no parts left out, nothing learned, no slot for the calendar.
public struct AnswerFace: Equatable, Sendable {
  public var text: String?
  public var preview: String?
  /// Answered, and this device doesn't know with what: a line says so.
  public var elsewhere = false
  public var leftOut: [AskCard.Part] = []
  public var risks: [AskCard.Risk] = []
  public var learned: Value?
  /// The meeting time the answer accepts.
  public var slot: AskCard.Part?
}

extension CirclesModel {
  /// Whether [c] has its answer: signed here and on its way to the server, or taken by it.
  public func answered(_ c: AskCard) -> Bool { c.hasAnswer || c.state == "sent" || decidedHere.contains(c.ask) }

  public func face(_ c: AskCard) -> AnswerFace {
    let draft = AnswerFace(text: c.body, preview: c.preview, leftOut: c.parts.filter { !$0.draft }, risks: c.saidRisks, learned: c.learned,
                           slot: c.parts.first { $0.intent == "meeting_request" && $0.slotStart != nil })
    guard answered(c) else { return draft }
    guard let a = signedAnswer(c) else { return AnswerFace(elsewhere: true) }
    var face = AnswerFace(text: a.text, preview: a.preview)
    switch a.kind {
    case .refusal, .own: return face
    case .draft, .partial:
      (face.leftOut, face.risks, face.learned) = (draft.leftOut, draft.risks, draft.learned)
      face.slot = draft.slot.flatMap { a.kind == .draft || $0.draft ? $0 : nil }
      return face
    }
  }

  /// What this device signed for the answer [c] has now; nil when it signed none, or another one may have taken its
  /// place since.
  func signedAnswer(_ c: AskCard) -> SignedAnswer? {
    guard let a = signedAnswers[c.ask] else { return nil }
    if decidedHere.contains(c.ask) { return a }
    guard a.taken, answered(c) else { return nil }
    if let was = a.slot, let now = c.decided?["slot_at"]?.int, was == now { return a }
    return a.card == c.cardSHA256 && a.undo == undoVersion(c.ask) ? a : nil
  }

  private func undoVersion(_ ask: String) -> Int { ledger.version("release", "undo:\(ask)") }

  /// Keeps what [decisions] sign while [sign] does it, so the cards show it from the first moment; nothing is kept of
  /// what was not signed.
  func keeping(_ decisions: [(AskCard, AskCard.Decision)], _ sign: () async -> Written) async -> Written {
    changeSigned { all in
      for (c, d) in decisions {
        guard let t = try? c.texts(d) else { all[c.ask] = nil; continue }
        all[c.ask] = SignedAnswer(kind: SignedAnswer.Kind(d), text: t.text, preview: t.preview, card: c.cardSHA256, undo: undoVersion(c.ask), until: c.expiresAt + 86_400_000)
      }
    }
    let w = await sign()
    // refused at the old heads, it is signed again and sent on its own: the card still waits with it
    if !w.kept { forgetSigned(decisions.map(\.0.ask).filter { !decidedHere.contains($0) }) }
    return w
  }

  /// What became of the decisions of [asks] the server answered with [results]: taken, with when each goes out, or not.
  func signedTaken(_ asks: [String], _ results: [Value]) {
    changeSigned { all in
      for ask in asks {
        let r = results.first { $0["ask"]?.string == ask }
        if let r, r["state"]?.string != "queued" { all[ask] = nil; continue }
        all[ask]?.taken = true
        if let slot = r?["slot_at"]?.int { all[ask]?.slot = slot }
      }
    }
  }

  /// This device is removed, or he signs out: none of the texts stay on it.
  func clearSigned() { changeSigned { $0 = [:] } }

  func forgetSigned(_ asks: [String]) { changeSigned { for a in asks { $0[a] = nil } } }

  /// The time each of [seen] goes out, once the server says it. [seen] are the cards from before the newest chains were
  /// asked for: an undo made elsewhere since the answer is in those chains, so a later answer's time is never taken for
  /// this one's.
  func learnSlots(_ seen: [AskCard]) {
    guard ledger.failure == nil else { return }
    changeSigned { all in
      for c in seen {
        guard let at = c.decided?["slot_at"]?.int, let a = all[c.ask], a.taken, a.card == c.cardSHA256, a.undo == undoVersion(c.ask) else { continue }
        all[c.ask]?.slot = at
      }
    }
  }

  private func changeSigned(_ f: (inout [String: SignedAnswer]) -> Void) {
    var all = signedAnswers
    f(&all)
    all = all.filter { $0.value.until > now() }
    guard all != signedAnswers else { return }
    signedAnswers = all
    // he signed out: nothing is written after the account's folder went
    guard var url = signedAnswersFile, !queue.closed else { return }
    guard !all.isEmpty else { try? FileManager.default.removeItem(at: url); return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let d = try? JSONEncoder().encode(all), (try? d.write(to: url, options: [.atomic, .completeFileProtection])) != nil else { return }
    var v = URLResourceValues()
    v.isExcludedFromBackup = true
    try? url.setResourceValues(v)
  }

  static func loadSigned(_ url: URL) -> [String: SignedAnswer] {
    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: SignedAnswer].self, from: $0) } ?? [:]
  }
}

extension SignedAnswer.Kind {
  init(_ d: AskCard.Decision) {
    self = switch d {
    case .drafted, .sentence: .draft
    case .owner: .own
    case .proposal(let p): p.kind == .refusal ? .refusal : .partial
    }
  }
}
