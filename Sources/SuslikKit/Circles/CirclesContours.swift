import CirclesCore
import Foundation

/// What Memory ▸ Contours tells circles after a change of his (ContoursModel.signing).
@MainActor public protocol ContoursSigning: AnyObject {
  /// The contours as they are now: signed as `contours.set` when they differ from the last signed list.
  func contoursChanged(_ contours: [Contour]) async
  /// A statement saved: its receivers signed as `statement.mark`, bound to the salted hash of its text.
  func statementSaved(id: String, text: String, contours: [String]) async
  /// A fact marked "May be quoted": signed as `quote.mark`, bound to the hash of the text he saw.
  func quoteMarked(ref: String, text: String, contours: [String]) async
  /// The page loaded: the first list is signed when none is yet (the genesis).
  func contoursLoaded(_ contours: [Contour]) async
}

// feature: contours.edit, contours.quote, statements.edit
extension CirclesModel: ContoursSigning {
  private var signsContours: Bool { available == true && canApprove }

  /// The contours as `contours.set` carries them: each with its version and flags.
  static func contoursSet(_ list: [Contour]) -> [(id: String, version: Int, neverOut: Bool, quotableOk: Bool, separate: Bool)] {
    list.map { c in
      let on = { (f: String) in c.flags.first { $0.id == f }?.on ?? false }
      return (c.id, c.version, on("never_out"), on("quotable_ok"), on("separate_storage"))
    }
  }

  public func contoursChanged(_ contours: [Contour]) async {
    guard signsContours, !contours.isEmpty else { return }
    let list = Self.contoursSet(contours)
    let signed = ledger.signedContours
    let same = signed.count == list.count && list.allSatisfy { c in
      guard let s = signed[c.id] else { return false }
      return s["version"]?.int == Int64(c.version) && s["never_out"]?.bool == c.neverOut && s["quotable_ok"]?.bool == c.quotableOk
        && s["separate_storage"]?.bool == c.separate
    }
    if !same { await signContours(list) }
  }

  /// The first list after the genesis (nothing signed yet): signed once, as the spec's "and at genesis".
  public func contoursLoaded(_ contours: [Contour]) async {
    guard signsContours, ledger.signedContours.isEmpty else { return }
    await contoursChanged(contours)
  }

  /// The circles a mark goes to: those whose policy already allows every contour of it (the owner widens a circle's
  /// policy to add one; a conflict is the policy's, shown on the circle).
  func receivers(_ contours: [String]) -> [String] {
    ledger.circleIDs.filter { id in
      guard let p = ledger.policy(id) else { return false }
      return !contours.isEmpty && Set(contours).isSubset(of: Set(p.contours))
    }
  }

  public func statementSaved(id: String, text: String, contours: [String]) async {
    guard signsContours else { return }
    await markStatement(id, text: text, contours: contours, circles: receivers(contours), people: [])
  }

  public func quoteMarked(ref: String, text: String, contours: [String]) async {
    // facts only (graph edges); an episode is never quoted
    guard signsContours, ref.hasPrefix("edge:") else { return }
    await markQuote(edge: ref, text: text, contours: contours, circles: receivers(contours), people: [])
  }
}
