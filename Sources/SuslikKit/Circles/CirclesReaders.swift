import CirclesCore
import Foundation

// The parts of the server that read his signed changes, each for itself (the asker page, the calendar signer, the list
// of quotes, the check of his own words): `readers` in GET circles/state. Any of them can hold an answer back, so a
// screen says which one is behind. What a reader has read is judged from its own signed mark against the chains this
// device verified; desk-core's word is taken only for what makes nothing look better than it is.

/// One part that isn't where it should be, as a banner says it.
public struct LateReader: Identifiable, Equatable, Sendable {
  public enum Why: Equatable, Sendable {
    /// Its signed mark lacks a change this device holds, for longer than it ever needs.
    case behind
    /// It stopped at a place it no longer knows, at [since] (ms, nil when it doesn't say). This app has no button for it
    /// yet, so the banner says what that means for him and asks for nothing.
    case waits(since: Int64?)
    /// It looks again by itself in a moment, as desk-core's sentence says: no fault, and nothing for him to do.
    case again(String)
    /// desk-core's own word on it: it never read the chains, refuses them, or doesn't answer.
    case said(String)
  }
  public let id: String
  public let name: String
  public let why: Why
  public var isFault: Bool { if case .again = why { false } else { true } }
}

extension CirclesModel {
  /// Signed marks as they came last, by the reader that signed them: the logs and every change's answer bring them too.
  func keepMarks(_ list: [Value]) {
    for m in list {
      guard let by = m["by"]?.string, ledger.pinnedComponents[by] != nil else { continue }
      readerMarks[by] = m
    }
    lookAtReaders()
  }

  /// Where every reader stands, from the newest answer, the newest marks and the newest chains. A change takes a reader a
  /// moment, so one is behind only once its own time is over (`late_after_s`); [readersDue] says when to look again.
  func lookAtReaders() {
    var late: [LateReader] = [], due: Int64?
    for r in state?["readers"]?.array ?? [] {
      guard let id = r["reader"]?.string else { continue }
      let name = r["name"]?.string ?? local.component(id)
      let standing = r["state"]?.string ?? ""
      if standing == "again" {
        late.append(LateReader(id: id, name: name, why: .again(r["why"]?.string ?? "")))
        // a little after its own time, so that the next answer has what became of it
        due = min(due ?? .max, max(r["again_at"]?.int ?? 0, now()) + 5_000)
        continue
      }
      if standing != "ok" {
        late.append(LateReader(id: id, name: name, why: standing == "waiting" ? .waits(since: r["since"]?.int) : .said(r["why"]?.string ?? "")))
        continue
      }
      // no mark yet, or none that gets old: nothing to compare
      guard let after = r["late_after_s"]?.int, let mark = readerMarks[id], let since = behind(mark, by: id) else { continue }
      let at = since + after * 1000
      if at <= now() {
        late.append(LateReader(id: id, name: name, why: .behind))
        due = min(due ?? .max, now() + 30_000)
      } else {
        due = min(due ?? .max, at)
      }
    }
    // the scheduled jobs (the list of quotes, the names, the calendar): one that failed, is late or never ran
    for j in state?["jobs"]?.array ?? [] where !["ok", "idle", "waiting"].contains(j["state"]?.string) {
      guard let id = j["job"]?.string, let name = j["name"]?.string, !late.contains(where: { $0.id == id }) else { continue }
      late.append(LateReader(id: id, name: name, why: .said(ServerLine.filled(j) ?? "")))
    }
    if lateReaders != late { lateReaders = late }
    if readersDue != due { readersDue = due }
  }

  /// Since when [mark] lacks something this device's chains hold, on the chains it names; nil while it is level. A change
  /// counts from the moment it was signed, and from when the server took it if this device sent it later. A mark that
  /// doesn't verify, or names other heads than the chains had there, proves nothing was read.
  func behind(_ mark: Value, by id: String) -> Int64? {
    guard let st = ledger.state else { return nil }
    func since(_ ts: Int64?) -> Int64 { max(ts ?? 0, changeTakenAt) }
    guard let o = ComponentSig.verify(signed: mark, kind: "mark", components: ledger.pinnedComponents.filter { $0.key == id }),
      let seqs = o["seqs"]?.object, let heads = o["heads"]?.object
    else { return since(nil) }
    var first: Int64?
    for (chain, n) in seqs {
      let records = st.records[chain] ?? [], read = Int(n.int ?? 0)
      guard read >= 0, read <= records.count else { continue }   // it has read more than this device has
      let head = read == 0 ? st.fingerprint : records[read - 1].hash
      if heads[chain]?.string != head { first = min(first ?? .max, since(nil)) }
      else if read < records.count { first = min(first ?? .max, since(records[read].ts)) }
    }
    return first
  }

  /// A screen with the banners: when a reader's time is over, its newest mark is fetched and looked at again.
  public func lookAgainAtReaders() async {
    guard let at = readersDue else { return }
    try? await Task.sleep(for: .milliseconds(max(0, at - now()) + 50))
    if Task.isCancelled { return }
    await loadState()
    await loadLogs()
  }

  /// What an undecided card waits for, beside its own ready line: his name or his home zone, while the chains here lack
  /// it, else the reader desk-core names.
  public func waitsLine(_ c: AskCard) -> String? {
    let ids: [String: AnswerNeed] = ["owner_name": .name, "home_zone": .zone]
    let unset = (c.item["unset"]?.array ?? []).compactMap { $0.string.flatMap { ids[$0] } }
    if let need = unset.first(where: answerNeeds.contains) { return "\(needTitle(need)). \(needLine(need))" }
    guard unset.isEmpty, c.item["waits_for"]?.array?.isEmpty == false else { return nil }
    return c.item["waits_line"]?.string
  }

  /// A late reader in words.
  public func lateLine(_ r: LateReader) -> (title: String, text: String?) {
    switch r.why {
    case .behind: (local("change.not_reached", ["component": local.component(r.id)]), nil)
    case .waits(let since): (readerTitle(r), [since.map { word("reader.waits.since").replacingOccurrences(of: "{at}", with: moment($0)) }, word("reader.waits")]
      .compactMap { $0 }.joined(separator: " "))
    case .said(let why), .again(let why): (readerTitle(r), why.isEmpty ? nil : why)
    }
  }

  private func readerTitle(_ r: LateReader) -> String { r.name.prefix(1).uppercased() + r.name.dropFirst() }
}
