import Foundation

/// The circles registry (frontdesk/circle_parts.json, as frontdesk/vectors/ticks.json's `table` copies it:
/// TicksTableData) and the parts of frontdesk/ticks.py this app signs and reads circles' policies by, the same way as
/// every reader: which record blocks (`blocks`), which policy.set2 body desk-core takes (`readable`), the policy.set2
/// body a choice signs (`set2Body`) and what a policy.set2 record releases (`derive`). Taken from the vendored table,
/// never from a server answer: a server that could change it could make a level mean more than the owner saw.
public enum Ticks {
  /// Why a choice makes no body (ticks.TickError): an unknown kind or level, a part that is gone or never shared, or the
  /// Blocked marker beside anything ticked.
  public struct Refused: Error, Equatable, CustomStringConvertible {
    public let description: String
    init(_ d: String) { description = d }
  }

  /// One level of a kind: its number from 1, whether the server enforces it, and what it signs into policy.set.
  struct Level: Equatable {
    let n: Int
    let enforced: Bool
    let grants: [String: String]
  }

  static let table: Value = (try? Value.parse(json: TicksTableData.json)) ?? .null
  /// The registry's version: a policy.set2 body's `registry`.
  public static var version: Int64 { table["version"]?.int ?? 0 }
  public static var tripLeadDays: Int { Int(table["trip_lead_days"]?.int ?? 3) }
  /// The cells that release nothing (ticks.NONE): `ask`, `off`, `never`.
  static let none: Set<String> = ["ask", "off", "never"]
  static let partPrefix = "ct_"

  /// The precisions of each intent, coarsest first, `none` first (frontdesk/render.py LADDER, less `other`): an intent's
  /// rank is its precision's place here.
  public static let ladder: [String: [String]] = {
    let days = ["none", "free_busy_day", "free_busy_travel_day", "segments"]
    return ["availability": days, "plans": days, "meeting_request": days, "whereabouts": ["none", "country", "city"],
            "recommendation": ["none", "quotable"], "preference": ["none", "quotable"], "status": ["none", "quotable"]]
  }()

  /// The registry's word [key] in [lang] (its circles, kinds and levels: `circle.blocked`), English when that language
  /// has none; nil when the registry has no such word.
  public static func registryWord(_ key: String, lang: String) -> String? {
    table["words"]?[lang]?[key]?.string ?? table["words"]?["en"]?[key]?.string
  }

  /// The kinds' ids, in the registry's order; [per]: only those with one level per circle ("kind") or per part ("part").
  public static func kinds(_ per: String? = nil) -> [String] {
    (table["kinds"]?.array ?? []).filter { per == nil || $0["per"]?.string == per }.compactMap { $0["id"]?.string }
  }

  static func levels(_ kind: String) -> [Level] {
    let k = (table["kinds"]?.array ?? []).first { $0["id"]?.string == kind }
    return (k?["levels"]?.array ?? []).map {
      Level(n: Int($0["n"]?.int ?? 0), enforced: $0["enforced"]?.bool == true, grants: $0["grants"]?.object?.compactMapValues(\.string) ?? [:])
    }
  }

  /// The levels a part of a kind not known yet may have (ticks._part_levels): up to the finest any part kind has,
  /// enforced only where every part kind enforces that level.
  static func partLevels() -> [Level] {
    let ks = kinds("part").map(levels)
    guard let first = ks.first else { return [] }
    return (1...max(1, ks.map(\.count).max() ?? 0)).map { n in
      let on = ks.allSatisfy { $0.count >= n && $0[n - 1].enforced }
      return Level(n: n, enforced: on, grants: on ? first[n - 1].grants : [:])
    }
  }

  static func isNone(_ v: Value?) -> Bool { v?.string.map { none.contains($0) } ?? false }

  /// The finest enforced level at or below [v]; a cell that releases nothing stays what it is (`never` falls back while it
  /// is not enforced).
  static func cap(_ levels: [Level], _ v: Value) throws -> Value {
    if let s = v.string, none.contains(s) {
      let cell = table["cells"]?[s]
      return cell?["enforced"]?.bool == true ? v : .text(cell?["until"]?.string ?? "ask")
    }
    guard case .int(let n) = v, n >= 1, n <= levels.count else { throw Refused("no level \(v.json)") }
    return levels.filter { $0.enforced && $0.n <= n }.map(\.n).max().map { .int(Int64($0)) } ?? "ask"
  }

  /// A part's kind, from its contours.set entry; nil when it has none the registry knows.
  static func partKind(_ id: String, _ contours: [String: Value]) -> String? {
    contours[id]?["kind"]?.string.flatMap { kinds("part").contains($0) ? $0 : nil }
  }

  static func levelsOf(_ part: String, _ contours: [String: Value]) -> [Level] { partKind(part, contours).map(levels) ?? partLevels() }

  /// The choice as it is signed (ticks.effective): each cell capped to what the server enforces.
  static func effective(levels lv: [String: Value], parts: [String: Value], contours: [String: Value]) throws -> (levels: [String: Value], parts: [String: Value]) {
    var levels: [String: Value] = [:], out: [String: Value] = [:]
    for k in kinds("kind") { levels[k] = try cap(Self.levels(k), lv[k] ?? "ask") }
    for (p, v) in parts {
      guard p.hasPrefix(partPrefix) else { throw Refused("no part \(p)") }
      let c = try cap(levelsOf(p, contours), v)
      out[p] = c == "ask" ? "off" : c
    }
    let unknown = Set(lv.keys).subtracting(kinds("kind"))
    if !unknown.isEmpty { throw Refused("no kind \(unknown.sorted())") }
    return (levels, out)
  }

  public static func rank(_ intent: String, _ precision: String) -> Int { ladder[intent]?.firstIndex(of: precision) ?? 0 }

  /// intent -> the finest precision any enforced cell grants it (ticks._grants).
  static func grants(levels: [String: Value], parts: [String: Value]) -> [String: String] {
    var sources: [[String: String]] = []
    for (k, v) in levels where !isNone(v) { if case .int(let n) = v { sources += Self.levels(k).filter { $0.n == Int(n) }.map(\.grants) } }
    let pl = partLevels().filter(\.enforced)
    for v in parts.values where !isNone(v) {
      if case .int(let n) = v, let lv = pl.filter({ $0.n <= Int(n) }).max(by: { $0.n < $1.n }) { sources.append(lv.grants) }
    }
    var out: [String: String] = [:]
    for g in sources { for (i, p) in g where out[i] == nil || rank(i, p) > rank(i, out[i]!) { out[i] = p } }
    return out
  }

  static func shareable(_ id: String, _ contours: [String: Value]) -> Bool {
    guard let c = contours[id]?.object else { return false }
    return c["deleted"]?.bool != true && c["never_out"]?.bool != true
  }

  /// The policy.set2 body [choice] ({levels, parts, blocked?}) signs (ticks.set2_body): the levels capped to what the
  /// server enforces, only the parts that are on. A choice with `blocked` (the Blocked circle) signs `blocked: true`, and
  /// must share nothing: every kind at a cell that releases nothing, every part off. Any other circle's body has no
  /// `blocked` key at all. Throws for a choice that makes no body.
  public static func set2Body(circle: String, choice: Value, contours: [String: Value]) throws -> Value {
    let eff = try effective(levels: choice["levels"]?.object ?? [:], parts: choice["parts"]?.object ?? [:], contours: contours)
    let on = eff.parts.filter { !isNone($0.value) }
    for p in on.keys.sorted() where !shareable(p, contours) { throw Refused("\(p) cannot be shared") }
    var body: [String: Value] = ["circle": .text(circle), "kinds": .object(eff.levels), "parts": .object(on), "registry": .int(version)]
    if let b = choice["blocked"], !b.isNull {
      guard b == .bool(true) else { throw Refused("`blocked` is true or left out") }
      guard on.isEmpty, eff.levels.values.allSatisfy(isNone) else { throw Refused("a blocked circle shares nothing") }
      body["blocked"] = true
    }
    return .object(body)
  }

  /// The policy.set2 body of a circle that shares nothing: marked Blocked ([blocked]), or not.
  public static func nothingBody(circle: String, blocked: Bool) -> Value {
    (try? set2Body(circle: circle, choice: ["levels": [:], "parts": [:], "blocked": blocked ? true : nil], contours: [:])) ?? .null
  }

  /// A policy.set2 body as every reader reads it (ticks._read), or nil when it is not one: exactly its keys, a level for
  /// every kind and part, every kind and level the registry's, every part one of his contours, the registry's version a
  /// number; the marker `blocked`, when there, exactly true with every kind at a cell that releases nothing and no part.
  static func read(_ body: Value, _ contours: [String: Value]) -> (levels: [String: Value], parts: [String: Value])? {
    guard let o = body.object, Set(o.keys).subtracting(["blocked"]) == ["circle", "kinds", "parts", "registry"], o["circle"]?.string != nil,
          let kinds = o["kinds"]?.object, let parts = o["parts"]?.object, case .int = o["registry"] else { return nil }
    if let b = o["blocked"], b != .bool(true) || !parts.isEmpty || !kinds.values.allSatisfy(isNone) { return nil }
    var ps: [String: Value] = [:]
    for (p, v) in parts {
      if case .int(let n) = v, n >= 1 { ps[p] = .int(min(n, Int64(levelsOf(p, contours).count))) } else { ps[p] = v }
    }
    return try? effective(levels: kinds, parts: ps, contours: contours)
  }

  /// Whether every reader reads this policy.set2 body as signed (ticks.readable): desk-core refuses any other (422
  /// bad_policy), and a reader given one anyway releases nothing.
  public static func readable(_ body: Value, contours: [String: Value]) -> Bool { read(body, contours) != nil }

  /// What a policy.set2 record releases (ticks.derive): its intents and contours as a policy.set of the same choice would
  /// have them. A body it cannot read releases nothing.
  public static func derive(_ body: Value, contours: [String: Value]) -> (intents: [String: String], contours: [String]) {
    guard let eff = read(body, contours) else { return ([:], []) }
    let parts = eff.parts.filter { !isNone($0.value) && shareable($0.key, contours) }
    let g = grants(levels: eff.levels, parts: parts)
    return (Dictionary(uniqueKeysWithValues: ladder.keys.map { ($0, g[$0] ?? "none") }), parts.keys.sorted())
  }

  /// Whether a circle's policy record, as signed, turns nothing on (ticks.shares_nothing): every kind and part at a cell
  /// that releases nothing, or no intent above `none` and no contour. A body of another shape is not.
  public static func sharesNothing(op: String, body: Value) -> Bool {
    guard let o = body.object else { return false }
    switch op {
    case "policy.set2":
      guard let k = o["kinds"]?.object, let p = o["parts"]?.object else { return false }
      return (Array(k.values) + Array(p.values)).allSatisfy(isNone)
    case "policy.set":
      let intents = o["intents"], contours = o["contours"]
      let noIntent = intents == nil || intents!.isNull || intents!.object.map { $0.values.allSatisfy { $0 == "none" } } == true
      return noIntent && (contours == nil || contours!.isNull || contours! == [])
    default:
      return false
    }
  }

  // MARK: the form: a circle's choice, read back and switched

  /// A circle's choice as the form holds it (ticks.py's `choice`): a level, `ask` or `never` per kind; a level or `off`
  /// per part (one of his contours); and the Blocked marker. What Save signs is `set2Body` of it.
  public struct Choice: Equatable, Sendable {
    public var levels: [String: Value]
    public var parts: [String: Value]
    public var blocked: Bool
    public init(levels: [String: Value] = [:], parts: [String: Value] = [:], blocked: Bool = false) {
      self.levels = levels; self.parts = parts; self.blocked = blocked
    }
    /// As set2Body takes it.
    public var value: Value {
      var o: [String: Value] = ["levels": .object(levels), "parts": .object(parts)]
      if blocked { o["blocked"] = true }
      return .object(o)
    }
    /// Whether anything is on: a kind at a level, or a part.
    public var sharesAny: Bool { (Array(levels.values) + Array(parts.values)).contains { Ticks.isOn($0) } }
    /// What Save signs: marked Blocked, nothing ticked, whatever the form still holds (his ticks come back if he unmarks
    /// it before saving).
    public var signed: Choice { blocked ? Choice(blocked: true) : self }
  }

  /// Whether a cell lets something go: a level, not `ask`, `off` or `never`.
  public static func isOn(_ v: Value?) -> Bool { if case .int(let n)? = v { n >= 1 } else { false } }

  /// One level a kind (or a part of [kind]) may be set to: its number, and whether the server keeps to it yet.
  public static func choices(kind: String?) -> [(n: Int, enforced: Bool)] { (kind.map(levels) ?? partLevels()).map { ($0.n, $0.enforced) } }

  /// A part's kind (work, interests, personal_life), from its contours.set entry; nil when it has none the registry knows.
  public static func kind(ofPart id: String, contours: [String: Value]) -> String? { partKind(id, contours) }

  /// The intents an automatic answer may go for (the registry's `automatic`), in its order.
  public static var automatic: [String] { (table["automatic"]?.array ?? []).compactMap(\.string) }

  /// intent -> precision [choice] lets go (ticks._grants of its effective cells); nothing for one that makes no body.
  public static func grants(_ choice: Choice, contours: [String: Value]) -> [String: String] {
    guard let eff = try? effective(levels: choice.levels, parts: choice.parts, contours: contours) else { return [:] }
    return grants(levels: eff.levels, parts: eff.parts)
  }

  /// The level a part takes when he switches it on (the level the registry proposes for its kind, else the coarsest),
  /// capped to what the server keeps to; `off` when it keeps to none.
  public static func partOn(_ part: String, contours: [String: Value]) -> Value {
    let own = partKind(part, contours).flatMap { table["proposals"]?[$0]?["own"]?.int } ?? 1
    let c = (try? cap(levelsOf(part, contours), .int(own))) ?? "ask"
    return c == "ask" ? "off" : c
  }

  /// The coarsest enforced level of [levels] that lets go at least what [intents] do (rounded up: a circle in the old
  /// form never reads back as telling less than goes); `ask` when nothing of it goes (ticks._covering).
  static func covering(_ levels: [Level], _ intents: [String: Value]) -> Value {
    let on = levels.filter(\.enforced)
    let mine = Set(on.flatMap { $0.grants.keys })
    func rk(_ i: String) -> Int { intents[i]?.string.map { rank(i, $0) } ?? 0 }
    guard !on.isEmpty, !mine.allSatisfy({ rk($0) == 0 }) else { return "ask" }
    for lv in on where mine.allSatisfy({ rk($0) <= rank($0, lv.grants[$0] ?? "none") }) { return .int(Int64(lv.n)) }
    return .int(Int64(on.last!.n))
  }

  /// A circle's newest policy record read back into the form (ticks.ticks_of): a policy.set2 as signed; a policy.set
  /// each kind at the coarsest enforced level that covers what it lets go and each contour it names at the part level
  /// that covers it; nothing signed yet, every kind at `ask`. One that blocks (`blocks`) reads back marked Blocked with
  /// nothing ticked, whichever form, so a Save of what is read keeps the block.
  public static func ticksOf(op: String?, body: Value?, contours: [String: Value]) -> Choice {
    let blocked = op.map { blocks(op: $0, body: body ?? .null) } ?? false
    let none = Choice(levels: Dictionary(uniqueKeysWithValues: kinds("kind").map { ($0, Value.text("ask")) }), blocked: blocked)
    guard let op, let body, !blocked else { return none }
    if op == "policy.set2" {
      guard let r = read(body, contours) else { return none }
      return Choice(levels: r.levels, parts: r.parts)
    }
    let intents = body["intents"]?.object ?? [:]
    var lv: [String: Value] = [:]
    for k in kinds("kind") { lv[k] = covering(levels(k), intents) }
    var held = covering(partLevels(), intents)
    if held == "ask", let w = intents["whereabouts"]?.string, rank("whereabouts", w) > 0, let first = partLevels().first(where: \.enforced) {
      held = .int(Int64(first.n))  // its trips go: at least on
    }
    var parts: [String: Value] = [:]
    for c in body["contours"]?.array?.compactMap(\.string) ?? [] { parts[c] = held == "ask" ? "off" : held }
    return Choice(levels: lv, parts: parts)
  }

  /// A kind's name in the registry's words ("Availability").
  public static func kindWord(_ kind: String, lang: String) -> String? { registryWord("type.\(kind)", lang: lang) }

  /// What a cell lets go, in the registry's words: a kind's level, a part's level by its kind (one of no known kind:
  /// only what he marked), or the cell ("Ask me", "Off").
  public static func levelWord(kind: String?, _ v: Value, lang: String) -> String? {
    if let s = v.string { return registryWord("cell.\(s)", lang: lang) }
    guard let kind else { return registryWord("level.marked", lang: lang) }
    return v.int.flatMap { registryWord("type.\(kind).\($0)", lang: lang) }
  }

  /// Whether a circle's newest policy record makes its list a block (ticks.blocks): anyone on it gets nothing from any
  /// circle, however many others they are in. A policy.set2 by its signed marker alone: a body with a `blocked` key
  /// blocks (any value, fail closed), one without never does, even when it shares nothing. A policy.set (the old form,
  /// before the marker) that shares nothing keeps blocking until he saves that circle again; one carrying `blocked`
  /// anyway blocks too.
  public static func blocks(op: String, body: Value) -> Bool {
    switch op {
    case "policy.set2": return body["blocked"] != nil && body.object != nil
    case "policy.set": return sharesNothing(op: op, body: body) || (body.object != nil && body["blocked"] != nil)
    default: return false
    }
  }
}
