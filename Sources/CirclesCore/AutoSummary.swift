import Foundation

/// The day's automatic answers (spec phase 3, API.md AutoSummary): desk-core keeps only counts and sealed parts,
/// `{day, sent: n, fell_back: n, sealed: [part]}`, one part per release run, sealed to the audit key (purpose
/// `digest`). Each opens to dCBOR `{v: 1, k: "auto_summary", day, sent: [{ask, person, intent, body, preview}],
/// fell_back: [{ask, person, reason}]}`; the app opens every part and merges them. A part that does not open, or
/// is another kind or another day, is left out (and counted in `unread`), never shown unchecked.
public struct AutoSummary: Sendable, Equatable {
  public struct Sent: Sendable, Equatable {
    public let ask, person, intent, body: String
    /// The same answer rendered in the owner's language (the card's preview); nil when the part has none.
    public var preview: String? = nil
    /// The owner's-language line to show under the body: only when it differs from what went.
    public var ownLanguage: String? { preview.flatMap { $0.isEmpty || $0 == body ? nil : $0 } }
  }
  public struct FellBack: Sendable, Equatable { public let ask, person, reason: String }

  public let day: String
  /// The counts desk-core keeps beside the parts.
  public let sentCount: Int
  public let fellBackCount: Int
  public let sent: [Sent]
  public let fellBack: [FellBack]
  /// Parts this device could not open.
  public let unread: Int

  public static func open(_ v: Value, auditSeeds: [Data]) -> AutoSummary? {
    guard let day = v["day"]?.string else { return nil }
    var sent: [Sent] = [], fell: [FellBack] = [], unread = 0
    for part in v["sealed"]?.array ?? [] {
      guard let s = part.string, let plain = try? Seal.open(seeds: auditSeeds, purpose: "digest", s), let p = try? DCBOR.decode(plain),
        p["v"]?.int == 1, p["k"]?.string == "auto_summary", p["day"]?.string == day
      else { unread += 1; continue }
      sent += (p["sent"]?.array ?? []).compactMap { x in
        guard let ask = x["ask"]?.string, let person = x["person"]?.string, let body = x["body"]?.string else { return nil }
        return Sent(ask: ask, person: person, intent: x["intent"]?.string ?? "other", body: body, preview: x["preview"]?.string)
      }
      fell += (p["fell_back"]?.array ?? []).compactMap { x in
        guard let ask = x["ask"]?.string, let person = x["person"]?.string else { return nil }
        return FellBack(ask: ask, person: person, reason: x["reason"]?.string ?? "other")
      }
    }
    return AutoSummary(day: day, sentCount: Int(v["sent"]?.int ?? Int64(sent.count)), fellBackCount: Int(v["fell_back"]?.int ?? Int64(fell.count)),
                       sent: sent, fellBack: fell, unread: unread)
  }
}
