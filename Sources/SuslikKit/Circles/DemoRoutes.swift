import CirclesCore
import Foundation

/// What desk-core takes on each route that writes a signed change (its own list: frontdesk/vectors/writes.json, which
/// DemoRoutesTests compares, and core_desk.verify_envelope): which changes, on which object, over which version, under
/// which op. The demo refuses everything else with the same answer, so a change the real server would refuse fails here
/// first.
enum DemoRoutes {
  /// `CHANGES_ROUTE`: the ops `POST circles/changes` takes.
  static let changes: Set<String> = ["asker.suspend", "contours.set", "policy.widen", "circle.members", "wording.set", "budgets.set", "owner.name",
                                     "statement.mark", "quote.mark", "trip.confirm", "stop.all", "lift.stop", "heads.min", "heads.accept", "approver.name", "contour.name",
                                     "settings.set", "home.set", "calendar.classify", "calendar.seen"]

  /// The changes a decision may carry beside its cards (`DECISION_CHANGES`), and a decision's own ops (proto.DECIDE_OPS).
  static let besideDecision: Set<String> = ["policy.widen", "parse.substitute", "slot.accept"], decide: Set<String> = ["asks.decide", "asks.decide1"]

  /// [ops]: the changes it takes. [text]: the op of a signed text (an own answer to check, a preview), no change at all.
  /// [subject]: the field each leaf must name the path's id in. [once]: the changes it takes exactly one of. [extra]: what rides beside the envelope.
  /// [set2Readable]: a policy.set2 every reader does not read as signed is refused (`set2_readable`: ticks.readable), and
  /// so is a policy.set carrying `blocked` (core_routes._apply_with_auto), 422 bad_policy.
  struct Route { var ops: Set<String> = []; var text: String? = nil; var decision = false; var subject: (key: String, id: String)? = nil; var once: Set<String> = []; var extra: Set<String> = []
                 var set2Readable = false }

  /// [path] without its query; nil: no route that takes a signature.
  static func route(_ method: String, _ path: String) -> Route? {
    let p = path.split(separator: "/").map(String.init)
    guard p.count > 2, p[0] == "api", p[1] == "v1" else { return nil }
    switch (method, p.dropFirst(2).first!, p.count) {
    case ("POST", "approvers", 3): return Route(ops: ["approver.add", "approver.name"], once: ["approver.add"], extra: ["agree_pub", "wraps"])
    case ("DELETE", "approvers", 4): return Route(ops: ["approver.revoke"], subject: ("key", p[3]), once: ["approver.revoke"], extra: ["wraps"])
    case ("POST", "approvers", 5) where p[4] == "rotate": return Route(ops: ["recovery.rotate"], once: ["recovery.rotate"], extra: ["blob", "wraps"])
    case ("POST", "approvers", 5) where p[4] == "cancel": return Route(ops: ["recovery.cancel"], once: ["recovery.cancel"], extra: ["wraps"])
    case ("POST", "trust-circles", 3):
      return Route(ops: ["circle.name", "policy.set", "policy.set2", "auto_switch.set", "circle.members"], once: ["circle.name"], set2Readable: true)
    case ("PATCH", "trust-circles", 4):
      return Route(ops: ["circle.name", "policy.set", "policy.set2", "auto_switch.set", "budgets.set", "circle.members"], subject: ("circle", p[3]), set2Readable: true)
    // a proposed circle accepted (suslik#273): desk-core's table (it takes exactly the body the proposal's ticks sign);
    // the apps here have no screen for proposals yet
    case ("POST", "trust-circles", 6) where p[3] == "proposals" && p[5] == "accept": return Route(ops: ["circle.name", "policy.set2", "circle.members"])
    case ("DELETE", "trust-circles", 4): return Route(ops: ["circle.delete"], subject: ("circle", p[3]))
    case ("PUT", "trust-circles", 5):
      let ops: [String: Set<String>] = ["members": ["circle.members"], "policy": ["policy.set", "policy.set2"], "auto": ["auto_switch.set"]]
      return ops[p[4]].map { Route(ops: $0, subject: ("circle", p[3]), set2Readable: p[4] == "policy") }
    case ("POST", "circles", 4) where p[3] == "people": return Route(ops: ["person.name", "circle.members", "person.registry"])
    case ("POST", "circles", 4) where p[3] == "changes": return Route(ops: changes)
    case ("POST", "askers", 4): return ["invites", "reinvite-all"].contains(p[3]) ? Route(ops: ["asker.invite"]) : nil
    case ("POST", "askers", 5) where p[4] == "nonce": return Route(ops: ["asker.pending", "asker.nonce"], subject: ("asker", p[3]))
    case ("POST", "askers", 5) where p[4] == "confirm": return Route(ops: ["asker.confirm"], subject: ("asker", p[3]), once: ["asker.confirm"])
    case ("DELETE", "askers", 4): return Route(ops: ["asker.revoke"], subject: ("asker", p[3]), once: ["asker.revoke"])
    case ("POST", "circles", 6) where p[3] == "people" && p[5] == "preview": return Route(text: "preview", extra: ["ask"])
    // a first-time asker put in a circle (suslik's first_askers)
    case ("POST", "circles", 6) where p[3] == "people" && p[5] == "place": return Route(ops: ["circle.members"])
    case ("POST", "asks", 4) where p[3] == "decisions": return Route(ops: besideDecision, decision: true)
    case ("POST", "asks", 5) where p[4] == "check": return Route(text: "draft.check", extra: ["text", "lang"])
    case ("POST", "asks", 5) where p[4] == "undo": return Route(ops: ["asks.undo"], subject: ("ask", p[3]), once: ["asks.undo"])
    case ("POST", "asks", 5) where p[4] == "release-hold": return Route(ops: ["hold.lift"], once: ["hold.lift"])
    default: return nil
    }
  }

  /// `OPS`: an op's chain and the object its body names; nil where the body names none.
  static func object(_ op: String, _ b: Value) -> (chain: String, obj: String)? {
    func of(_ chain: String, _ prefix: String, _ key: String) -> (chain: String, obj: String)? { b[key]?.string.map { (chain, prefix + $0) } }
    switch op {
    case "approver.add", "approver.revoke": return of("approvers", "approver:", "key")
    case "recovery.rotate", "recovery.cancel": return ("approvers", "recovery")
    case "asker.invite", "asker.pending", "asker.nonce", "asker.confirm", "asker.revoke", "asker.suspend": return of("askers", "", "asker")
    case "contours.set": return ("release", "contours")
    case "policy.set", "policy.set2": return of("release", "policy:", "circle")
    case "policy.widen":
      guard let p = b["person"]?.string, let which = b["intent"]?.string ?? b["contour"]?.string else { return nil }
      return ("release", "widen:\(p):\(which)")
    case "circle.members": return of("release", "members:", "circle")
    case "circle.delete": return of("release", "circle:", "circle")
    case "wording.set": return of("release", "wording:", "lang")
    case "budgets.set": return of("release", "budgets:", "scope")
    case "owner.name", "heads.min", "heads.accept": return ("release", op)
    case "quote.mark": return of("release", "quote:", "key")
    case "trip.confirm": return of("release", "trip:", "trip")
    case "auto_switch.set":
      guard let c = b["circle"]?.string, let i = b["intent"]?.string else { return nil }
      return ("release", "auto:\(c):\(i)")
    case "stop.all", "lift.stop": return ("release", "stop")
    case "asks.undo": return of("release", "undo:", "ask")
    case "person.name": return of("changes", "person:", "person")
    case "person.registry": return of("changes", "registry:", "person")
    case "circle.name": return of("changes", "circle:", "circle")
    case "approver.name": return of("changes", "approver:", "key")
    case "contour.name": return of("changes", "contour:", "contour")
    case "parse.substitute": return of("release", "parse:", "ask")
    case "slot.accept": return of("changes", "slot:", "ask")
    case "hold.lift": return of("changes", "hold:", "person")
    case "settings.set": return of("changes", "settings:", "key")
    case "home.set": return ("changes", "home")
    case "calendar.classify": return of("changes", "calendar:", "calendar")
    case "calendar.seen": return ("changes", "seen")
    default: return nil
    }
  }

  /// `CONTENT_FIELDS`: the field of a body that names a text row by its hash.
  static func textField(_ op: String) -> String? {
    switch op {
    case "person.name", "circle.name", "approver.name", "contour.name": "name_sha"
    case "home.set", "trip.confirm", "slot.accept", "statement.mark": "sha"
    default: nil
    }
  }

  static func refuse(_ status: Int, _ code: String, _ why: String, _ extra: [String: Value] = [:]) -> GatewayError {
    GatewayError(status: status, message: why, body: Value.object(extra.merging(["error": .text(why), "code": .text(code)]) { $1 }).jsonData)
  }

  /// desk-core's refusal of [body] on this route, nil when it takes it (or it is not signed at all). [version]: how many records an object has.
  /// [known]: the text rows the server already holds. [heads]: the chains' newest records, which a removal has to name.
  /// [contours]: the newest contours.set's, by id (a part's kind sets its levels).
  static func refusal(_ method: String, _ path: String, _ body: Value, version: (_ chain: String, _ obj: String) -> Int, known: (String) -> Bool,
                      heads: (now: [String: String], seqs: [String: Int])? = nil, contours: [String: Value] = [:]) -> GatewayError? {
    guard let o = body.object, o["env"] != nil else { return nil }
    guard let r = route(method, String(path.prefix { $0 != "?" })) else { return refuse(404, "not_found", "no route \(method) \(path) takes a signature") }
    guard let s = try? Envelope.Signed(wire: body), Set(o.keys).subtracting(r.extra).isSubset(of: ["env", "leaves", "sig", "content"]) else {
      return refuse(400, "bad_envelope", "the body is {env, leaves, sig}")
    }
    let envOp = s.env["op"]?.string ?? ""
    var before: [String: Int] = [:], first: String?
    for l in s.leaves.map(\.leaf) {
      let t = l["t"]?.string
      if t == "text", envOp == r.text { continue }
      if t == "decision.page" || t == "decision.sender", r.decision, decide.contains(envOp) { continue }
      guard t == "change", let op = l["op"]?.string, let chain = l["chain"]?.string, let obj = l["obj"]?.string, let b = l["body"] else {
        return refuse(400, "bad_leaf", "a leaf of a kind this route does not take")
      }
      let named = op == "statement.mark" ? (chain == "release" && obj.hasPrefix("statement:st_") ? (chain, obj) : nil) : object(op, b)
      guard r.ops.contains(op), let named, named == (chain, obj) else { return refuse(400, "op_not_here", "\(op) does not belong on this route") }
      // a leaf counts the ones before it on the same object: a stale first one, a gap or a version named twice is refused;
      // on the approvers chain and beside a decision there is no second one
      let key = "\(chain):\(obj)", now = version(chain, obj)
      guard l["base_version"]?.int == Int64(now + before[key, default: 0]) else {
        return refuse(409, "stale", "replay the logs and sign again", ["versions": .object([key: .int(Int64(now))])])
      }
      if !r.decision, chain != "approvers" { before[key, default: 0] += 1 }
      if let subject = r.subject, b[subject.key]?.string ?? b["scope"]?.string != subject.id { return refuse(400, "bad_leaf", "a leaf names another \(subject.key)") }
      if let sha = textField(op).flatMap({ b[$0]?.string }) {
        guard let row = body["content"]?[sha] else {
          if known(sha) { first = first ?? op; continue }
          return refuse(400, "bad_content", "a leaf names text that was not sent")
        }
        guard Set(row.object?.keys.map { $0 } ?? []) == ["salt", "text"], (row["text"]?.string?.count ?? .max) <= 4000, (try? Bytes.dhash(row)) == sha else {
          return refuse(400, "bad_content", "a content row does not match its hash")
        }
      }
      first = first ?? op
    }
    if r.once.contains(where: { op in s.leaves.count(where: { $0.leaf["op"]?.string == op }) != 1 }) { return refuse(400, "bad_leaf", "one change") }
    if r.set2Readable {
      let changes = s.leaves.map(\.leaf)
      // a policy.set2 every reader reads as signed, or none: one it cannot read would release nothing (the Blocked marker
      // beside a tick, or a marker that is not true, is none); the old form has no marker at all
      if changes.contains(where: { $0["op"]?.string == "policy.set2" && !Ticks.readable($0["body"] ?? .null, contours: contours) }) {
        return refuse(422, "bad_policy", "a policy.set2 body is {circle, kinds, parts, registry} of levels, with `blocked: true` only when every kind is ask, off or never and no part is on")
      }
      if changes.contains(where: { $0["op"]?.string == "policy.set" && $0["body"]?["blocked"] != nil }) {
        return refuse(422, "bad_policy", "a policy.set never carries `blocked`: Blocked is a policy.set2")
      }
    }
    if r.decision { return nil }
    if let text = r.text { return envOp == text ? nil : refuse(400, "op_not_here", "the envelope's op") }
    guard r.ops.contains(envOp) else { return refuse(400, "op_not_here", "the envelope's op") }
    guard envOp == first else { return refuse(400, "bad_envelope", "an envelope's op is its first leaf's op") }
    if envOp == "approver.revoke", let heads, s.env["heads"]?["approvers"]?.string != heads.now["approvers"] {
      return refuse(409, "heads", "signed before the newest device change: replay the logs and sign again",
                    ["heads": .object(heads.now.mapValues { .text($0) }), "seqs": .object(heads.seqs.mapValues { .int(Int64($0)) })])
    }
    return nil
  }
}
