import CirclesCore
import Foundation
import Observation

/// What he is writing himself on an ask (Edit, "Add a sentence"), kept on this device from his first letter until the
/// answer has gone out: the server drafts an open card again whenever something behind it changes, and an answer it took
/// can still come back. His own words must outlive both, a closed sheet and a closed app. In the account's folder, sealed as the outbox's file is and out
/// of every backup; it goes when he signs out, when this device is removed and when circles starts afresh, and it is
/// never logged. The demo keeps it in memory only.
@MainActor @Observable
public final class OwnTexts {
  /// Being written; signed and on its way; signed, and it came back or never went.
  public enum Stage: String, Codable, Sendable { case writing, onItsWay, notSent }

  public struct Text: Codable, Equatable, Sendable {
    public var ask: String
    /// One sentence under the answer as drafted, or the whole answer in his own words.
    public var sentence: Bool
    public var text: String
    public var at: Int64
    /// A card whose answer with it did not go says so until he writes on.
    public var stage: Stage = .writing
    /// The server's time of the asks on screen when its answer was taken: only a later list says what became of it.
    public var asksAt: Int64?
    /// The asks have shown its answer waiting to go since: one gone from them after that went out.
    public var seenWaiting: Bool?
  }

  private struct Kept: Codable {
    var genesis: String?
    var texts: [Text]
  }

  public private(set) var texts: [Text] = []
  /// The genesis these belong to: circles started afresh has none of them.
  @ObservationIgnored private var genesis: String?
  @ObservationIgnored private let url: URL?
  @ObservationIgnored private var closed = false
  /// An ask ends after a week at most (its ttl); a day more, and nothing can use its text.
  nonisolated static let longest: Int64 = 8 * 86_400_000

  public init(url: URL?, now: Int64) {
    self.url = url
    guard let url, let d = try? Data(contentsOf: url), let k = try? JSONDecoder().decode(Kept.self, from: d) else { return }
    genesis = k.genesis
    texts = k.texts.filter { now - $0.at < Self.longest }
    if texts != k.texts { save() }
  }

  public func text(_ ask: String, sentence: Bool) -> Text? { texts.first { $0.ask == ask && $0.sentence == sentence } }

  /// [text] as he has it now; an empty one is none.
  func keep(_ text: String, ask: String, sentence: Bool, now: Int64, stage: Stage = .writing) {
    let old = self.text(ask, sentence: sentence)
    if old?.text == text, old?.stage == stage { return }
    texts.removeAll { $0.ask == ask && $0.sentence == sentence }
    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      texts.append(Text(ask: ask, sentence: sentence, text: text, at: now, stage: stage))
    }
    save()
  }

  /// The texts on [ask] are now at [stage].
  func mark(_ ask: String, _ stage: Stage, asksAt: Int64? = nil) {
    guard texts.contains(where: { $0.ask == ask && $0.stage != stage }) else { return }
    for i in texts.indices where texts[i].ask == ask { (texts[i].stage, texts[i].asksAt, texts[i].seenWaiting) = (stage, asksAt, nil) }
    save()
  }

  /// The asks show [ask]'s answer waiting to go.
  func waits(_ ask: String) {
    guard texts.contains(where: { $0.ask == ask && $0.stage == .onItsWay && $0.seenWaiting != true }) else { return }
    for i in texts.indices where texts[i].ask == ask && texts[i].stage == .onItsWay { texts[i].seenWaiting = true }
    save()
  }

  /// The ask's answer went out, or it will get none.
  func drop(_ asks: [String]) {
    guard texts.contains(where: { asks.contains($0.ask) }) else { return }
    texts.removeAll { asks.contains($0.ask) }
    save()
  }

  /// Kept for the circles of the genesis [pin] alone: started afresh, they have none of it.
  func belong(to pin: String) {
    guard genesis != pin else { return }
    if genesis != nil { texts = [] }
    genesis = pin
    save()
  }

  func clear() {
    texts = []
    save()
  }

  /// The account is leaving this device: nothing is kept, and nothing is written after its folder goes.
  func close() {
    clear()
    closed = true
  }

  private func save() {
    guard var url, !closed else { return }
    guard !texts.isEmpty else { try? FileManager.default.removeItem(at: url); return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let d = try? JSONEncoder().encode(Kept(genesis: genesis, texts: texts)),
      (try? d.write(to: url, options: [.atomic, .completeFileProtection])) != nil
    else { return }
    var v = URLResourceValues()
    v.isExcludedFromBackup = true
    try? url.setResourceValues(v)
  }
}

extension CirclesModel {
  /// His own words on [ask] as this device keeps them.
  public func ownText(_ ask: String, sentence: Bool) -> String? { texts.text(ask, sentence: sentence)?.text }

  public func keepOwnText(_ text: String, ask: String, sentence: Bool) { texts.keep(text, ask: ask, sentence: sentence, now: now()) }

  /// What a card says when his own answer to it was signed and did not go: that, and that his text is still here.
  public func notSentLine(_ c: AskCard) -> String? {
    guard !c.hasAnswer, !decidedHere.contains(c.ask), texts.texts.contains(where: { $0.ask == c.ask && $0.stage == .notSent }) else { return nil }
    return word("own.notSent")
  }

  /// [w] will not go any more to [asks]: his own words in it are kept, for the cards that are open again.
  func keepText(of w: SignedWrite, _ asks: Set<String>) {
    guard w.kind == .decide else { return }
    for l in Self.leaves(w) where l["t"]?.string == "decision.sender" {
      guard let ask = l["ask"]?.string, asks.contains(ask), let text = l["body"]?["text"]?.string else { continue }
      texts.keep(text, ask: ask, sentence: l["kind"]?.string != AskCard.Kind.owner.rawValue, now: now(), stage: .notSent)
    }
  }

  /// What became of the answers his texts went out with, as the asks say now: sent, the text is done with; its ask open
  /// again, the answer came back, and the card says that his text is still here. One he took back himself is marked by
  /// `undo`, and says nothing.
  func followTexts() {
    let at = asksAnswer?["updated"]?.int ?? 0
    for c in cards {
      if c.decided?["state"]?.string == "sent" { texts.drop([c.ask]) } else if c.hasAnswer { texts.waits(c.ask) }
      for t in texts.texts where t.ask == c.ask && t.stage == .onItsWay && !c.hasAnswer && at > t.asksAt ?? 0 {
        texts.mark(c.ask, c.decided?["state"]?.string == "undone" ? .writing : .notSent)
      }
    }
    // an answer waits in the asks until it is sent, and one that didn't go is open there again: gone from them, it went
    let listed = Set(cards.map(\.ask))
    texts.drop(texts.texts.filter { $0.stage == .onItsWay && $0.seenWaiting == true && !listed.contains($0.ask) }.map(\.ask))
  }

  /// The texts this device may keep: none once it is removed, or once circles starts afresh.
  func checkTexts() {
    // a pin that can't be read now (a locked keychain) is no other genesis
    if let pin = device.pinnedFingerprint { texts.belong(to: pin) }
    if let key = device.keyID, ledger.state?.approvers[key]?.revokedAt != nil { texts.clear(); clearSigned() }
  }

  /// He signs out of this account: what circles kept beside the chains goes, and nothing more is written or sent.
  public func signedOut() {
    clearSigned()
    queue.close()
    narrowings.close()
    texts.close()
    device.keepSetUp(nil)
    setUp = nil
  }
}
