import CirclesCore
import Foundation

/// The contours' names, signed (docs/API.md "A contour's name"): Memory's own names are nobody's signature, so a circle
/// takes a contour only under the name he confirmed here. The first time, the contours and all their names go in one
/// save; later a new contour, or one renamed in Memory, waits for its "Confirm name", its signed name in force until then.
extension CirclesModel {
  public struct NameToConfirm: Identifiable, Equatable, Sendable {
    public let id: String
    /// The name exactly as its row shows it, which is what is signed.
    public let name: String
    /// The signed name it would take the place of; nil for a contour that has none.
    public let signed: String?
    /// For a contour in no signed list yet, which goes in with its name: whether it never leaves, and Memory's marks.
    public var locked = false
    public var marks: [String] = []
  }

  /// The contours as the server lists them, or Memory's own where its answer has none yet.
  private var listedNames: [(id: String, name: String?)] {
    let listed = circlesAnswer?["contours"]?.array ?? []
    return listed.isEmpty ? firstContours.map { ($0.id, $0.name) } : listed.compactMap { c in c["id"]?.string.map { ($0, c["unsigned_name"]?.string) } }
  }

  /// Whether some contour is in no signed list yet: the list then goes in the same save as the names.
  public var contoursToSign: Bool {
    let signed = ledger.signedContours
    return signed.isEmpty || listedNames.contains { signed[$0.id] == nil }
  }

  /// The names waiting for his signature: what Memory calls each contour, where the verified chain says another name or
  /// none. One with nothing readable in it is not offered (the server refuses it, and nobody could tell what it is), nor
  /// one of a contour that is in no list he signed or can sign now.
  public var namesToConfirm: [NameToConfirm] {
    guard canApprove else { return [] }
    let contours = ledger.signedContours
    // one already signed and waiting for a connection is not asked again
    let going = Set(queue.pending.filter { (try? Value.parse(json: $0.body))?["env"]?["op"]?.string == "contour.name" }.flatMap { $0.target.split(separator: ",").map(String.init) })
    return listedNames.compactMap { id, now in
      guard !going.contains(id), let name = OneLine.clean(now), contours[id] != nil || firstContours.contains(where: { $0.id == id }) else { return nil }
      let signed = ledger.contourName(id)
      guard signed != name else { return nil }
      guard contours[id] == nil, let new = firstContours.first(where: { $0.id == id }) else { return NameToConfirm(id: id, name: name, signed: signed) }
      return NameToConfirm(id: id, name: name, signed: signed, locked: new.flag(ContourFlag.neverOut)?.on == true, marks: new.badges)
    }
  }

  /// What is said under a name that waits: nobody confirmed it yet, or which name stays in force until he does.
  public func nameLine(_ n: NameToConfirm) -> String {
    guard let old = n.signed else { return word("contour.name.unsigned") }
    return ServerLine.filled(word("contour.name.renamed"), ["name": n.name, "old": old]) ?? word("contour.name.unsigned")
  }

  /// The list with Memory's new contours in it; one he signed before keeps what he signed, so nothing changes unshown.
  private var listWithNew: [(id: String, version: Int, neverOut: Bool, quotableOk: Bool, separate: Bool)] {
    let signed = ledger.signedContours
    let new = Self.contoursSet(firstContours.filter { signed[$0.id] == nil })
    return signed.sorted { $0.key < $1.key }.filter { $0.value["deleted"]?.bool != true }.map { id, c in
      (id, Int(c["version"]?.int ?? 1), c["never_out"]?.bool == true, c["quotable_ok"]?.bool == true, c["separate_storage"]?.bool == true)
    } + new
  }

  /// Signs [names], each as its row showed it, in one save with one confirmation. A contour in no signed list yet brings
  /// the list with it (`contours.set`; at the first set-up, all of them), as a name needs its contour. → whether it was signed and is on its way.
  @discardableResult
  public func confirmNames(_ names: [NameToConfirm]) async -> Bool {
    if contoursToSign { await readContours?() }
    // only what still waits, by the same name: a list the server changed meanwhile is read again first
    let waiting = namesToConfirm
    guard !names.isEmpty, names.allSatisfy(waiting.contains) else { return false }
    var leaves: [Value] = [], rows: [ContentRow] = []
    for n in names {
      let row = ContentRow(n.name)
      rows.append(row)
      leaves.append(leaf("changes", "contour.name", "contour:\(n.id)", ["contour": .text(n.id), "name_sha": .text(row.hash)]))
    }
    // the names first: the envelope's op is theirs (docs/API.md "Signed changes")
    if names.contains(where: { ledger.signedContours[$0.id] == nil }) { leaves.append(contoursLeaf(listWithNew)) }
    let w = await signed(op: "contour.name", leaves: leaves, path: "api/v1/circles/changes", extra: Self.content(rows),
                         target: names.map(\.id).joined(separator: ","), reason: names.map(\.name).joined(separator: ", "))
    await loadCircles()
    return w.kept
  }
}
