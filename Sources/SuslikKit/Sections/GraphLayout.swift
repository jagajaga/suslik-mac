import Foundation

// feature: graphs
/// Where each node of a graph answer goes, worked out once (off the main thread) and then left still: the same answer
/// always gets the same picture, and nothing drifts while he reads it.
///
/// - network, person: a force layout (repulsion, ties as springs, each circle drawn together), the server's pins kept;
/// - path: him on the left, them on the right, the places they share in a row above, mutual contacts in rows below
///   (best first), a chain of people along the line between;
/// - meetings: meetings down the left by date (newest on top), the people and topics on the right in the order that
///   crosses the fewest lines.
///
/// Units are points at a zoom of 1 (the canvas scales positions, never the dots), y down.
public struct GraphLayout: Hashable, Sendable {
  /// A circle drawn as a region of its own (the contexts answer): its middle and radius, in layout units.
  public struct Disc: Hashable, Sendable {
    public var centre: CGPoint
    public var radius: CGFloat
    public init(centre: CGPoint, radius: CGFloat) { self.centre = centre; self.radius = radius }
  }

  public var points: [String: CGPoint]
  public var bounds: CGRect
  /// Labels go to this side of the node first (the meetings column: to the left).
  public var leftLabels: Set<String>
  /// The circles' regions, by group id (contexts only).
  public var discs: [Int: Disc]

  public init(points: [String: CGPoint], leftLabels: Set<String> = [], discs: [Int: Disc] = [:]) {
    self.points = points
    self.leftLabels = leftLabels
    self.discs = discs
    // The dots and the regions' extremes (min and max: the same box whatever order the dictionaries give).
    var ends = Array(points.values)
    for d in discs.values {
      ends.append(CGPoint(x: d.centre.x - d.radius, y: d.centre.y - d.radius))
      ends.append(CGPoint(x: d.centre.x + d.radius, y: d.centre.y + d.radius))
    }
    bounds = GraphLayout.box(ends)
  }

  /// A dot's radius in points: 4 to 13 by weight, the subjects a little bigger.
  public static func radius(_ n: GraphNode) -> CGFloat {
    let base = 4 + 9 * sqrt(max(0, min(1, n.weight)))
    return CGFloat(n.focus ? base + 3 : base)
  }

  public static func make(_ a: GraphAnswer) -> GraphLayout {
    switch a.view {
    case "meetings": return bipartite(a)
    case "path": return path(a)
    case "network" where a.ranked: return worlds(a)
    case "network" where a.contexts: return contexts(a)
    default: return a.nodes.contains { $0.meta.circle != nil } ? circles(a) : force(a, cohesion: a.view == "network")
    }
  }

  // MARK: circles

  /// His worlds as worlds: each circle in a disc of its own (as big as it has people), the discs packed so circles with
  /// many ties between them sit side by side; inside a disc its people by their ties, the heaviest in the middle, and
  /// those with ties into other circles leaning towards them. A person's network: the person in the middle, their
  /// circles around them.
  static func circles(_ a: GraphAnswer) -> GraphLayout {
    let nodes = a.nodes
    guard !nodes.isEmpty else { return GraphLayout(points: [:]) }
    let centre = nodes.first { $0.focus && $0.pin != nil }
    func circle(_ n: GraphNode) -> Int { n.meta.circle ?? (1000 + n.group) }
    let members = Dictionary(grouping: nodes.filter { $0.id != centre?.id }, by: circle)
    let ids = members.keys.sorted { (members[$0]!.count, -$0) > (members[$1]!.count, -$1) }
    let byId = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
    // How strongly each two circles are tied.
    var between: [Int: [Int: Double]] = [:]
    for e in a.edges {
      guard let s = byId[e.source], let t = byId[e.target], s.id != centre?.id, t.id != centre?.id else { continue }
      let (cs, ct) = (circle(s), circle(t))
      guard cs != ct else { continue }
      between[cs, default: [:]][ct, default: 0] += 0.3 + e.weight
      between[ct, default: [:]][cs, default: 0] += 0.3 + e.weight
    }

    // The discs: each as big as its people need, then packed.
    let disc = Dictionary(uniqueKeysWithValues: ids.map { c in (c, 26 * sqrt(Double(members[c]!.count)) + 14) })
    var cx: [Int: Double] = [:], cy: [Int: Double] = [:]
    let golden = Double.pi * (3 - sqrt(5))
    for (i, c) in ids.enumerated() {
      let a = Double(i) * golden + (centre == nil ? 0 : 0.5)
      let r = centre == nil && i == 0 ? 0 : 60 + 70 * sqrt(Double(i))
      cx[c] = cos(a) * r; cy[c] = sin(a) * r
    }
    let gap = 26.0
    let hub = centre.map { _ in 34.0 }
    for it in 0..<500 {
      let step = 8 * (1 - Double(it) / 500) + 0.5
      var fx: [Int: Double] = [:], fy: [Int: Double] = [:]
      for (i, c) in ids.enumerated() {
        for d in ids[(i + 1)...] {
          var ex = cx[d]! - cx[c]!, ey = cy[d]! - cy[c]!
          var dist = sqrt(ex * ex + ey * ey)
          if dist < 0.01 { ex = 1; ey = 0.3; dist = 1 }
          let want = disc[c]! + disc[d]! + gap
          // Overlapping discs push apart hard; tied ones pull together until they touch.
          var f = dist < want ? (want - dist) * 0.5 : -min(1.5, (between[c]?[d] ?? 0) * 0.08) * (dist - want) * 0.02
          if dist >= want, between[c]?[d] == nil { f = 0 }
          fx[c, default: 0] -= ex / dist * f; fy[c, default: 0] -= ey / dist * f
          fx[d, default: 0] += ex / dist * f; fy[d, default: 0] += ey / dist * f
        }
        // The person in the middle is a disc too, that nothing covers.
        if let hub {
          let dist = max(0.01, sqrt(cx[c]! * cx[c]! + cy[c]! * cy[c]!))
          let want = disc[c]! + hub + gap
          if dist < want { fx[c, default: 0] += cx[c]! / dist * (want - dist) * 0.5; fy[c, default: 0] += cy[c]! / dist * (want - dist) * 0.5 }
        }
        // All of them towards the middle, so the packing stays round and tight.
        fx[c, default: 0] -= cx[c]! * 0.02; fy[c, default: 0] -= cy[c]! * 0.02
      }
      for c in ids {
        let len = sqrt(fx[c, default: 0] * fx[c, default: 0] + fy[c, default: 0] * fy[c, default: 0])
        guard len > 0 else { continue }
        let m = min(len, step * 4)
        cx[c]! += fx[c]! / len * m; cy[c]! += fy[c]! / len * m
      }
    }

    // Inside each disc.
    var points: [String: CGPoint] = [:]
    if let centre { points[centre.id] = .zero }
    for c in ids {
      let list = members[c]!.sorted { ($0.weight, $0.id) > ($1.weight, $1.id) }
      let rim = disc[c]!
      let local = Set(list.map(\.id))
      var x: [Double] = [], y: [Double] = []
      // A sunflower: the heaviest in the middle, the rest in rings around them.
      for i in list.indices {
        let r = (rim - 12) * sqrt((Double(i) + 0.5) / Double(list.count))
        x.append(cos(Double(i) * golden) * r); y.append(sin(Double(i) * golden) * r)
      }
      let index = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1.id, $0) })
      let inner = a.edges.compactMap { e -> (Int, Int, Double)? in
        guard let s = index[e.source], let t = index[e.target] else { return nil }
        return (s, t, e.weight)
      }
      // Ties leaving the circle: the direction they pull in (towards the other circle, or the person in the middle).
      let outward: [(Int, Double, Double)] = a.edges.compactMap { e in
        let (inside, other) = local.contains(e.source) ? (e.source, e.target) : local.contains(e.target) ? (e.target, e.source) : ("", "")
        guard let i = index[inside], !local.contains(other), let o = byId[other] else { return nil }
        let ox = o.id == centre?.id ? 0 : (cx[circle(o)] ?? 0), oy = o.id == centre?.id ? 0 : (cy[circle(o)] ?? 0)
        let dx = ox - cx[c]!, dy = oy - cy[c]!
        let d = max(1, sqrt(dx * dx + dy * dy))
        return (i, dx / d, dy / d)
      }
      let k = max(18, rim / sqrt(Double(list.count)) * 1.1)
      for it in 0..<300 {
        let t = 6 * (1 - Double(it) / 300) + 0.3
        var fx = [Double](repeating: 0, count: list.count), fy = fx
        for i in list.indices {
          for j in (i + 1)..<list.count {
            var ex = x[i] - x[j], ey = y[i] - y[j]
            var d2 = ex * ex + ey * ey
            if d2 < 0.01 { ex = 0.1; ey = 0.1; d2 = 0.02 }
            let f = k * k / d2
            fx[i] += ex * f; fy[i] += ey * f; fx[j] -= ex * f; fy[j] -= ey * f
          }
        }
        for (s, tt, w) in inner {
          let ex = x[s] - x[tt], ey = y[s] - y[tt]
          let d = sqrt(ex * ex + ey * ey) + 0.01
          let f = d / k * (0.4 + 0.6 * w)
          fx[s] -= ex * f; fy[s] -= ey * f; fx[tt] += ex * f; fy[tt] += ey * f
        }
        for (i, ux, uy) in outward { fx[i] += ux * k * 0.35; fy[i] += uy * k * 0.35 }
        for i in list.indices {
          // The disc's edge holds them in.
          let r = sqrt(x[i] * x[i] + y[i] * y[i])
          if r > rim - 10 { fx[i] -= x[i] / r * (r - rim + 10) * 3; fy[i] -= y[i] / r * (r - rim + 10) * 3 }
          fx[i] -= x[i] * 0.04; fy[i] -= y[i] * 0.04
          let len = sqrt(fx[i] * fx[i] + fy[i] * fy[i])
          guard len > 0 else { continue }
          let m = min(len, t)
          x[i] += fx[i] / len * m; y[i] += fy[i] / len * m
        }
      }
      for (i, n) in list.enumerated() { points[n.id] = CGPoint(x: cx[c]! + x[i], y: cy[c]! + y[i]) }
    }
    // Last, no two dots on top of each other.
    var xs = nodes.map { Double(points[$0.id]!.x) }, ys = nodes.map { Double(points[$0.id]!.y) }
    separate(&xs, &ys, radius: nodes.map(GraphLayout.radius), fixed: nodes.map { $0.id == centre?.id })
    for (i, n) in nodes.enumerated() { points[n.id] = CGPoint(x: xs[i], y: ys[i]) }
    return GraphLayout(points: points)
  }

  // MARK: worlds (ranked circles)

  // feature: graphs.circles.zoom
  /// Two people who show at the fitted zoom are at least this far apart (layout units); two who first show at zoom z
  /// at least spacing / z: on screen the same distance at the zoom both appear (dots keep their size as he zooms).
  public static let spacing: CGFloat = 76

  /// His worlds, ranked (2026-11-19 late): each circle a disc as big as its people need, the discs packed so circles
  /// that share people sit side by side; then everyone, in reveal order, at the free spot of their own circle's disc
  /// nearest to where they belong (its middle for its leads, towards their other circles for a bridge, beside the
  /// people they are tied to), kept spacing / max(their two reveal zooms) from everyone placed before. Revealing never
  /// moves a dot, and a dot revealed by zooming in lands where there is room for it at that zoom. The regions drawn are
  /// the spec's: the middle of a circle's own people, radius the 85th percentile of their distances plus 18.
  static func worlds(_ a: GraphAnswer) -> GraphLayout {
    let people = a.nodes.filter { $0.kind != .you }
    guard !people.isEmpty else { return GraphLayout(points: [:]) }
    let S = Double(spacing)
    let reveal = GraphReveal.revealScales(a, base: GraphReveal.layoutBase)
    func own(_ n: GraphNode) -> Int { n.meta.circle ?? n.meta.circles.first ?? n.group }
    let byId = Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0) })
    let ids = Array(Set(people.map(own)).union(a.groups.map(\.circleId))).sorted()
    let members = Dictionary(grouping: people, by: own)
    // How much two circles share: people in both, and ties between them.
    var shared: [Int: [Int: Double]] = [:]
    for n in people where n.meta.circles.count > 1 {
      let cs = n.meta.circles
      for i in cs.indices { for j in cs.indices where i != j { shared[cs[i], default: [:]][cs[j], default: 0] += 1 } }
    }
    for e in a.edges {
      guard let s = byId[e.source], let t = byId[e.target], own(s) != own(t) else { continue }
      shared[own(s), default: [:]][own(t), default: 0] += 0.5
      shared[own(t), default: [:]][own(s), default: 0] += 0.5
    }
    // A disc holds its people at the spacing each needs (hexagonal packing, with slack for the free-spot search).
    let disc: [Int: Double] = Dictionary(uniqueKeysWithValues: ids.map { c in
      let area = (members[c] ?? []).reduce(0.0) { sum, n in let d = S / (reveal[n.id] ?? 1); return sum + d * d * 0.87 }
      return (c, (area / .pi).squareRoot() * 1.32 + 18)
    })
    let order = ids.sorted { (disc[$0]!, -$0) > (disc[$1]!, -$1) }
    var cx: [Int: Double] = [:], cy: [Int: Double] = [:]
    let golden = Double.pi * (3 - sqrt(5))
    for (i, c) in order.enumerated() {
      let ang = Double(i) * golden
      let r = i == 0 ? 0 : 1.6 * (disc[order[0]]! + disc[c]!) * sqrt(Double(i)) / 2
      cx[c] = cos(ang) * r; cy[c] = sin(ang) * r
    }
    // Room between discs for a circle's title and the bridges' lines.
    let gap = 52.0
    for it in 0..<700 {
      let step = 10 * (1 - Double(it) / 700) + 0.4
      var fx: [Int: Double] = [:], fy: [Int: Double] = [:]
      for (i, c) in order.enumerated() {
        for d in order[(i + 1)...] {
          var ex = cx[d]! - cx[c]!, ey = cy[d]! - cy[c]!
          var dist = sqrt(ex * ex + ey * ey)
          if dist < 0.01 { ex = 1; ey = 0.4; dist = 1 }
          let want = disc[c]! + disc[d]! + gap
          let tie = shared[c]?[d] ?? 0
          let f = dist < want ? (want - dist) * 0.5 : tie > 0 ? -min(3, 0.8 + tie * 0.2) * (dist - want) * 0.05 : -(dist - want) * 0.004
          fx[c, default: 0] -= ex / dist * f; fy[c, default: 0] -= ey / dist * f
          fx[d, default: 0] += ex / dist * f; fy[d, default: 0] += ey / dist * f
        }
        // Gently towards the middle, wider than tall (a window is).
        fx[c, default: 0] -= cx[c]! * 0.012; fy[c, default: 0] -= cy[c]! * 0.022
      }
      for c in order {
        let len = sqrt(fx[c, default: 0] * fx[c, default: 0] + fy[c, default: 0] * fy[c, default: 0])
        guard len > 0 else { continue }
        let m = min(len, step * 4)
        cx[c]! += fx[c]! / len * m; cy[c]! += fy[c]! / len * m
      }
    }

    // Everyone, in reveal order, at the best free spot of their own disc.
    var candidates: [Int: [(Double, Double)]] = [:]
    for c in ids {
      let m = members[c]?.count ?? 0
      let k = max(80, 14 * m)
      let rim = max(8, disc[c]! - 10)
      candidates[c] = (0..<k).map { i in
        let r = rim * ((Double(i) + 0.5) / Double(k)).squareRoot()
        return (cx[c]! + cos(Double(i) * golden) * r, cy[c]! + sin(Double(i) * golden) * r)
      }
    }
    let rankOrder = a.revealOrder.compactMap { byId[$0] }
    var placed: [(id: String, x: Double, y: Double, z: Double)] = []
    var points: [String: CGPoint] = [:]
    var ties: [String: [(String, Double)]] = [:]
    for e in a.edges where e.strong {
      ties[e.source, default: []].append((e.target, e.weight)); ties[e.target, default: []].append((e.source, e.weight))
    }
    for n in rankOrder {
      let c = own(n)
      let z = reveal[n.id] ?? 1
      // Where they belong: the middle; a bridge leans towards their other circles; then beside whom they are tied to.
      var tx = cx[c]!, ty = cy[c]!
      let others = n.meta.circles.filter { $0 != c && cx[$0] != nil }
      if !others.isEmpty {
        var ux = 0.0, uy = 0.0
        for o in others { let dx = cx[o]! - cx[c]!, dy = cy[o]! - cy[c]!; let d = max(1, sqrt(dx * dx + dy * dy)); ux += dx / d; uy += dy / d }
        let len = sqrt(ux * ux + uy * uy)
        if len > 0.01 { tx += ux / len * disc[c]! * 0.55; ty += uy / len * disc[c]! * 0.55 }
      }
      var wx = 0.0, wy = 0.0, ws = 0.0
      for (o, w) in ties[n.id] ?? [] {
        guard let p = points[o], let on = byId[o], own(on) == c else { continue }
        wx += Double(p.x) * (0.3 + w); wy += Double(p.y) * (0.3 + w); ws += 0.3 + w
      }
      if ws > 0 { tx = tx * 0.45 + wx / ws * 0.55; ty = ty * 0.45 + wy / ws * 0.55 }
      var best: (Int, Double)?
      var fallback: (Int, Double)?
      for (i, q) in (candidates[c] ?? []).enumerated() {
        // How far from the nearest placed dot, in units of what that pair needs (1 = just enough).
        var room = Double.infinity
        for p in placed {
          let need = S / max(z, p.z)
          let d = ((q.0 - p.x) * (q.0 - p.x) + (q.1 - p.y) * (q.1 - p.y)).squareRoot() / need
          if d < room { room = d; if room < 1 && fallback.map({ room <= $0.1 }) == true { break } }
        }
        let toTarget = (q.0 - tx) * (q.0 - tx) + (q.1 - ty) * (q.1 - ty)
        if room >= 1 {
          if toTarget < (best?.1 ?? .infinity) { best = (i, toTarget) }
        } else if room > (fallback?.1 ?? -1) {
          fallback = (i, room)
        }
      }
      let pick = best?.0 ?? fallback?.0
      let q = pick.map { candidates[c]![$0] } ?? (tx, ty)
      if let pick { candidates[c]!.remove(at: pick) }
      placed.append((n.id, q.0, q.1, z))
      points[n.id] = CGPoint(x: q.0, y: q.1)
    }
    // Last, no two dots on top of each other (the spacing already keeps them apart; this only catches a crowded disc).
    var xs = people.map { Double(points[$0.id]!.x) }, ys = people.map { Double(points[$0.id]!.y) }
    separate(&xs, &ys, radius: people.map(GraphLayout.radius), fixed: people.map { _ in false }, gap: 6)
    for (i, n) in people.enumerated() { points[n.id] = CGPoint(x: xs[i], y: ys[i]) }
    return GraphLayout(points: points, discs: regions(a, points: points, fallback: ids.reduce(into: [:]) { $0[$1] = Disc(centre: CGPoint(x: cx[$1]!, y: cy[$1]!), radius: CGFloat(disc[$1]!)) }))
  }

  /// Each circle's region: the middle of its own people, radius the 85th percentile of their distances from it plus 18
  /// (spec §5), never smaller than 30; a circle with no people of its own keeps its packed disc.
  public static func regions(_ a: GraphAnswer, points: [String: CGPoint], fallback: [Int: Disc] = [:]) -> [Int: Disc] {
    var out = fallback
    for g in a.groups {
      let ps = a.ownMembers(of: g.circleId).compactMap { points[$0] }
      guard !ps.isEmpty else { continue }
      let mx = ps.map(\.x).reduce(0, +) / CGFloat(ps.count), my = ps.map(\.y).reduce(0, +) / CGFloat(ps.count)
      let d = ps.map { hypot($0.x - mx, $0.y - my) }.sorted()
      let r = d[min(d.count - 1, Int(Double(d.count) * 0.85))] + 18
      out[g.circleId] = Disc(centre: CGPoint(x: mx, y: my), radius: max(30, r))
    }
    return out
  }

  // MARK: contexts

  /// His circles as the places he is in them (a small group chat, a meeting series, a company): each a disc with its
  /// people inside, as big as it has people; discs that share people side by side; someone in two or more circles
  /// between those circles, outside each of them (a bridge, plain to see). He himself is in all of them, so he is not
  /// drawn.
  static func contexts(_ a: GraphAnswer) -> GraphLayout {
    let people = a.nodes.filter { $0.kind != .you }
    guard !people.isEmpty else { return GraphLayout(points: [:]) }
    // An organisation only says where someone works: they sit in their group or meeting series, and only those
    // make a bridge (the organisation's region holds the ones it is all there is for).
    let orgs = Set(a.groups.filter { $0.kind == "org" }.map { $0.circle ?? $0.id })
    func circles(_ n: GraphNode) -> [Int] {
      let all = n.meta.circles.isEmpty ? [n.meta.circle ?? n.group] : n.meta.circles
      let own = all.filter { !orgs.contains($0) }
      return own.isEmpty ? Array(all.prefix(1)) : own
    }
    // Every circle gets a region, even one whose people all sit elsewhere.
    let ids = Array(Set(people.flatMap(circles)).union(a.groups.map { $0.circle ?? $0.id })).sorted()
    let solo = Dictionary(grouping: people.filter { circles($0).count == 1 }, by: { circles($0)[0] })
    let bridges = people.filter { circles($0).count > 1 }
    // How many people two circles share: they are packed side by side.
    var shared: [Int: [Int: Double]] = [:]
    for b in bridges {
      let cs = circles(b)
      for i in cs.indices { for j in cs.indices where i != j { shared[cs[i], default: [:]][cs[j], default: 0] += 1 } }
    }
    let disc = Dictionary(uniqueKeysWithValues: ids.map { c in (c, 24 * sqrt(Double(max(1, solo[c]?.count ?? 0))) + 30) })
    let order = ids.sorted { (disc[$0]!, -$0) > (disc[$1]!, -$1) }
    var cx: [Int: Double] = [:], cy: [Int: Double] = [:]
    let golden = Double.pi * (3 - sqrt(5))
    for (i, c) in order.enumerated() {
      let ang = Double(i) * golden
      let r = i == 0 ? 0 : 90 * sqrt(Double(i))
      cx[c] = cos(ang) * r; cy[c] = sin(ang) * r
    }
    // Room between discs: a bridge (and its label) fits between two that share them; a title fits above each.
    let gap = 56.0
    for it in 0..<600 {
      let step = 8 * (1 - Double(it) / 600) + 0.4
      var fx: [Int: Double] = [:], fy: [Int: Double] = [:]
      for (i, c) in order.enumerated() {
        for d in order[(i + 1)...] {
          var ex = cx[d]! - cx[c]!, ey = cy[d]! - cy[c]!
          var dist = sqrt(ex * ex + ey * ey)
          if dist < 0.01 { ex = 1; ey = 0.4; dist = 1 }
          let want = disc[c]! + disc[d]! + gap
          let tie = shared[c]?[d] ?? 0
          // Circles that share people pull together hard (their bridges sit in the gap between them).
          let f = dist < want ? (want - dist) * 0.5 : tie > 0 ? -min(3, 0.8 + tie * 0.5) * (dist - want) * 0.06 : 0
          fx[c, default: 0] -= ex / dist * f; fy[c, default: 0] -= ey / dist * f
          fx[d, default: 0] += ex / dist * f; fy[d, default: 0] += ey / dist * f
        }
        // Gently towards the middle, wider than tall (a window is).
        fx[c, default: 0] -= cx[c]! * 0.012; fy[c, default: 0] -= cy[c]! * 0.02
      }
      for c in order {
        let len = sqrt(fx[c, default: 0] * fx[c, default: 0] + fy[c, default: 0] * fy[c, default: 0])
        guard len > 0 else { continue }
        let m = min(len, step * 4)
        cx[c]! += fx[c]! / len * m; cy[c]! += fy[c]! / len * m
      }
    }
    var points: [String: CGPoint] = [:]
    // Inside each disc: a sunflower, the heaviest in the middle.
    for c in order {
      let list = (solo[c] ?? []).sorted { ($0.weight, $0.id) > ($1.weight, $1.id) }
      let rim = disc[c]! - 16
      for (i, n) in list.enumerated() {
        let r = list.count == 1 ? 0 : rim * sqrt((Double(i) + 0.5) / Double(list.count))
        points[n.id] = CGPoint(x: cx[c]! + cos(Double(i) * golden) * r, y: cy[c]! + sin(Double(i) * golden) * r)
      }
    }
    // Bridges: between their circles, just outside the discs.
    for b in bridges.sorted(by: { $0.id < $1.id }) {
      let cs = circles(b).filter { cx[$0] != nil }
      // In the gap between the two of its circles whose rims are closest (with three or more, the others are
      // usually beside them anyway).
      var best: (Int, Int, Double)?
      for (i, c) in cs.enumerated() {
        for d in cs[(i + 1)...] {
          let gapCD = sqrt(pow(cx[d]! - cx[c]!, 2) + pow(cy[d]! - cy[c]!, 2)) - disc[c]! - disc[d]!
          if gapCD < (best?.2 ?? .infinity) { best = (c, d, gapCD) }
        }
      }
      var x = cs.map { cx[$0]! }.reduce(0, +) / Double(max(1, cs.count))
      var y = cs.map { cy[$0]! }.reduce(0, +) / Double(max(1, cs.count))
      if let (c, d, gapCD) = best {
        let dx = cx[d]! - cx[c]!, dy = cy[d]! - cy[c]!
        let len = max(0.01, sqrt(dx * dx + dy * dy))
        // Close circles: in the gap. Far ones (others packed between): just outside the first, facing the other.
        let t = gapCD <= 90 ? (disc[c]! + gapCD / 2) / len : (disc[c]! + 16) / len
        x = cx[c]! + dx * t; y = cy[c]! + dy * t
      }
      for _ in 0..<40 {
        var moved = false
        for c in ids {
          let dx = x - cx[c]!, dy = y - cy[c]!
          let d = sqrt(dx * dx + dy * dy)
          let need = disc[c]! + 14
          guard d < need else { continue }
          let (ux, uy) = d < 0.01 ? (0.0, -1.0) : (dx / d, dy / d)
          x = cx[c]! + ux * need; y = cy[c]! + uy * need
          moved = true
        }
        if !moved { break }
      }
      points[b.id] = CGPoint(x: x, y: y)
    }
    var xs = people.map { Double(points[$0.id]!.x) }, ys = people.map { Double(points[$0.id]!.y) }
    separate(&xs, &ys, radius: people.map(GraphLayout.radius), fixed: people.map { _ in false }, gap: 8)
    for (i, n) in people.enumerated() { points[n.id] = CGPoint(x: xs[i], y: ys[i]) }
    let discs = Dictionary(uniqueKeysWithValues: ids.map { ($0, Disc(centre: CGPoint(x: cx[$0]!, y: cy[$0]!), radius: CGFloat(disc[$0]!))) })
    return GraphLayout(points: points, discs: discs)
  }

  // MARK: force

  static func force(_ a: GraphAnswer, cohesion: Bool, iterations: Int = 600) -> GraphLayout {
    let nodes = a.nodes
    let n = nodes.count
    guard n > 0 else { return GraphLayout(points: [:]) }
    if n == 1 { return GraphLayout(points: [nodes[0].id: .zero]) }
    let index = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
    let radius = nodes.map(GraphLayout.radius)
    // The area grows with the number of dots, so 60 dots are as far apart as 10.
    let R = 46 * sqrt(Double(n))
    let k = 2.1 * R / sqrt(Double(n))
    let slots = Array(Set(nodes.map(\.group))).sorted()
    let focus = nodes.firstIndex { $0.focus && $0.pin != nil }

    var x = [Double](repeating: 0, count: n), y = [Double](repeating: 0, count: n)
    var fixed = [Bool](repeating: false, count: n)
    for (i, nd) in nodes.enumerated() {
      if let p = nd.pin { x[i] = p.x * R * 1.1; y[i] = p.y * R * 1.1; fixed[i] = true; continue }
      let h1 = Self.unit(nd.id, 1), h2 = Self.unit(nd.id, 2)
      if focus != nil {
        // Around the person: strong ties close, weak ones further out.
        let a = 2 * Double.pi * h1
        let r = R * (0.3 + 0.55 * (1 - nd.weight)) + R * 0.1 * h2
        x[i] = cos(a) * r; y[i] = sin(a) * r
      } else {
        // Each colour starts in its own sector, so circles settle apart instead of tangled.
        let s = Double(slots.firstIndex(of: nd.group) ?? 0)
        let a = 2 * Double.pi * (s + 0.15 + 0.7 * h1) / Double(max(1, slots.count))
        let r = R * (0.35 + 0.5 * h2)
        x[i] = cos(a) * r; y[i] = sin(a) * r
      }
    }
    let edges = a.edges.compactMap { e -> (Int, Int, Double)? in
      guard let s = index[e.source], let t = index[e.target] else { return nil }
      return (s, t, e.weight)
    }

    var dx = [Double](repeating: 0, count: n), dy = [Double](repeating: 0, count: n)
    for it in 0..<iterations {
      let progress = Double(it) / Double(iterations)
      let temperature = R * 0.25 * pow(1 - progress, 1.5) + 0.3
      for i in 0..<n { dx[i] = 0; dy[i] = 0 }
      for i in 0..<n {
        for j in (i + 1)..<n {
          var ex = x[i] - x[j], ey = y[i] - y[j]
          var d2 = ex * ex + ey * ey
          if d2 < 0.01 { ex = Self.unit("\(i)-\(j)", 3) - 0.5; ey = 0.5 - Self.unit("\(j)-\(i)", 4); d2 = ex * ex + ey * ey + 0.01 }
          let f = k * k / d2
          dx[i] += ex * f; dy[i] += ey * f
          dx[j] -= ex * f; dy[j] -= ey * f
        }
      }
      for (s, t, w) in edges {
        let ex = x[s] - x[t], ey = y[s] - y[t]
        let d = sqrt(ex * ex + ey * ey) + 0.01
        let f = d / k * (0.35 + 0.65 * w)
        dx[s] -= ex * f; dy[s] -= ey * f
        dx[t] += ex * f; dy[t] += ey * f
      }
      if cohesion {
        // Each circle pulls its own together (the grey "other circles" do not: they are many small ones).
        var cx: [Int: (Double, Double, Int)] = [:]
        for i in 0..<n where nodes[i].group >= 0 {
          let c = cx[nodes[i].group] ?? (0, 0, 0)
          cx[nodes[i].group] = (c.0 + x[i], c.1 + y[i], c.2 + 1)
        }
        for i in 0..<n where nodes[i].group >= 0 {
          guard let c = cx[nodes[i].group], c.2 > 1 else { continue }
          dx[i] -= (x[i] - c.0 / Double(c.2)) * 0.06 * k / 10
          dy[i] -= (y[i] - c.1 / Double(c.2)) * 0.06 * k / 10
        }
      }
      for i in 0..<n where !fixed[i] {
        // A weak pull to the middle keeps loose dots from drifting off.
        dx[i] -= x[i] * 0.012 * k / 10
        dy[i] -= y[i] * 0.012 * k / 10
        let len = sqrt(dx[i] * dx[i] + dy[i] * dy[i])
        guard len > 0 else { continue }
        let step = min(len, temperature)
        x[i] += dx[i] / len * step
        y[i] += dy[i] / len * step
      }
    }
    separate(&x, &y, radius: radius, fixed: fixed)
    var points: [String: CGPoint] = [:]
    for (i, nd) in nodes.enumerated() { points[nd.id] = CGPoint(x: x[i], y: y[i]) }
    return GraphLayout(points: points)
  }

  /// No two dots on top of each other: pairs closer than their radii and a gap are pushed apart.
  static func separate(_ x: inout [Double], _ y: inout [Double], radius: [CGFloat], fixed: [Bool], gap: Double = 10) {
    let n = x.count
    for _ in 0..<120 {
      var moved = false
      for i in 0..<n {
        for j in (i + 1)..<n {
          let need = Double(radius[i] + radius[j]) + gap
          var ex = x[j] - x[i], ey = y[j] - y[i]
          var d = sqrt(ex * ex + ey * ey)
          guard d < need else { continue }
          if d < 0.001 { ex = 1; ey = 0; d = 1 }
          let push = (need - d) / 2 + 0.01
          let ux = ex / d, uy = ey / d
          switch (fixed[i], fixed[j]) {
          case (true, true): continue
          case (true, false): x[j] += ux * push * 2; y[j] += uy * push * 2
          case (false, true): x[i] -= ux * push * 2; y[i] -= uy * push * 2
          case (false, false): x[i] -= ux * push; y[i] -= uy * push; x[j] += ux * push; y[j] += uy * push
          }
          moved = true
        }
      }
      if !moved { break }
    }
  }

  // MARK: path

  static func path(_ a: GraphAnswer) -> GraphLayout {
    let span = 320.0
    var points: [String: CGPoint] = [:]
    let pinned = a.nodes.filter { $0.pin != nil }
    for n in pinned { points[n.id] = CGPoint(x: n.pin!.x * span, y: n.pin!.y * span) }
    let left = pinned.map { points[$0.id]!.x }.min() ?? -span * 0.82
    let right = pinned.map { points[$0.id]!.x }.max() ?? span * 0.82
    let inner = (left + 70)...(right - 70)

    /// [list] in rows of at most [perRow], the first row [start] away from the line, each further one [step] more.
    func rows(_ list: [GraphNode], perRow: Int, start: Double, step: Double) {
      for (r, row) in stride(from: 0, to: list.count, by: perRow).map({ Array(list[$0..<min(list.count, $0 + perRow)]) }).enumerated() {
        let y = start + Double(r) * step
        // Rows after the first are shifted by half a place, so their labels do not sit on the ones above.
        let shift = r % 2 == 1 ? 0.5 : 0
        let slots = Double(max(row.count, 1)) + (r % 2 == 1 ? 1 : 0)
        for (i, n) in row.enumerated() {
          let t = row.count == 1 && shift == 0 ? 0.5 : (Double(i) + 0.5 + shift) / slots
          points[n.id] = CGPoint(x: inner.lowerBound + (inner.upperBound - inner.lowerBound) * t, y: y)
        }
      }
    }

    let rank = Dictionary(uniqueKeysWithValues: (a.summary?.mutual ?? []).enumerated().map { ($1, $0) })
    let rest = a.nodes.filter { points[$0.id] == nil }
    let places = rest.filter { $0.kind == .place }
    let chainOrder = a.summary?.chain ?? []
    let chain = rest.filter { $0.isChain }.sorted { (chainOrder.firstIndex(of: $0.id) ?? 99) < (chainOrder.firstIndex(of: $1.id) ?? 99) }
    let mutual = rest.filter { $0.isMutual && !$0.isChain && $0.kind != .place }.sorted { (rank[$0.id] ?? 999, -$0.weight) < (rank[$1.id] ?? 999, -$1.weight) }
    let others = rest.filter { $0.kind != .place && !$0.isChain && !$0.isMutual }.sorted { $0.weight > $1.weight }

    rows(places, perRow: 4, start: -120, step: -56)
    // The chain on the line itself, between the two of them.
    for (i, n) in chain.enumerated() {
      let t = (Double(i) + 1) / Double(chain.count + 1)
      points[n.id] = CGPoint(x: left + (right - left) * t, y: 0)
    }
    rows(mutual, perRow: 5, start: places.isEmpty && chain.isEmpty ? 90 : 110, step: 54)
    let mutualRows = (mutual.count + 4) / 5
    rows(others, perRow: 5, start: 110 + Double(mutualRows) * 54 + (mutual.isEmpty ? 0 : 20), step: 54)
    return GraphLayout(points: points)
  }

  // MARK: meetings

  static func bipartite(_ a: GraphAnswer) -> GraphLayout {
    let meetings = a.nodes.filter { $0.kind == .meeting }.sorted { ($0.meta.date ?? $0.subtitle ?? "", $0.id) > ($1.meta.date ?? $1.subtitle ?? "", $1.id) }
    let index = Dictionary(uniqueKeysWithValues: meetings.enumerated().map { ($1.id, Double($0)) })
    let others = a.nodes.filter { $0.kind != .meeting }
    // Each person or topic beside the meetings that name it (the mean of their rows): the fewest crossing lines.
    let centre: [String: Double] = Dictionary(uniqueKeysWithValues: others.map { o in
      let rows = a.edges(of: o.id).compactMap { index[$0.other(o.id)] }
      return (o.id, rows.isEmpty ? Double(meetings.count) : rows.reduce(0, +) / Double(rows.count))
    })
    let right = others.sorted { (centre[$0.id]!, -$0.weight, $0.id) < (centre[$1.id]!, -$1.weight, $1.id) }
    // More of them than meetings: in two or three columns side by side, taken in turn, so each column has room for its
    // dots and the order down the page stays the order that crosses least.
    let columns = min(3, max(1, Int((Double(right.count) / Double(max(meetings.count, 12))).rounded(.up))))
    let rowsTall = Double(max(meetings.count, (right.count + columns - 1) / columns, 1))
    let height = max(rowsTall * 28, 200)
    var points: [String: CGPoint] = [:]
    for (i, m) in meetings.enumerated() { points[m.id] = CGPoint(x: 0, y: (Double(i) + 0.5) * height / Double(meetings.count)) }
    for (i, o) in right.enumerated() {
      points[o.id] = CGPoint(x: 330 + Double(i % columns) * 230, y: (Double(i) + 0.5) * height / Double(right.count))
    }
    return GraphLayout(points: points, leftLabels: Set(meetings.map(\.id)))
  }

  // MARK: helpers

  public static func box<S: Sequence>(_ points: S) -> CGRect where S.Element == CGPoint {
    var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
    for p in points { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
    guard minX.isFinite else { return .zero }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  /// A stable number in 0..<1 for a string (FNV-1a): the same id starts in the same place on every Mac.
  static func unit(_ s: String, _ salt: UInt64) -> Double {
    var h: UInt64 = 0xcbf29ce484222325 ^ (salt &* 0x9E3779B97F4A7C15)
    for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
    h ^= h >> 33; h = h &* 0xff51afd7ed558ccd; h ^= h >> 33
    return Double(h % 1_000_000) / 1_000_000
  }
}

/// Which labels fit, and where: the subjects' always, then the biggest dots' first, each beside its dot where it
/// overlaps no other label, no dot, and stays inside the view (as the chat's graph widget decides).
public enum GraphLabels {
  public struct Request: Hashable, Sendable {
    public var id: String
    /// The dot's centre and radius, in the view.
    public var anchor: CGPoint
    public var radius: CGFloat
    public var size: CGSize
    /// Always labelled (the subjects, the hovered and the selected dot).
    public var must: Bool
    public var priority: Double
    public var left: Bool
    /// Only on its side ([left] or right), nowhere else: a column's labels stay in their column's margin.
    public var sideOnly: Bool
    /// Under the dot first (the two ends of a path: their line runs out sideways).
    public var below: Bool
    public init(id: String, anchor: CGPoint, radius: CGFloat, size: CGSize, must: Bool = false, priority: Double = 0, left: Bool = false,
                sideOnly: Bool = false, below: Bool = false) {
      self.id = id; self.anchor = anchor; self.radius = radius; self.size = size; self.must = must; self.priority = priority; self.left = left
      self.sideOnly = sideOnly; self.below = below
    }
  }

  /// The rectangle of each label that is shown.
  /// [existing]: labels placed before (a first pass), kept and avoided.
  public static func place(_ requests: [Request], in bounds: CGRect, gap: CGFloat = 4, existing: [String: CGRect] = [:],
                           dots extra: [(id: String, c: CGPoint, r: CGFloat)] = []) -> [String: CGRect] {
    let dots = requests.map { (id: $0.id, c: $0.anchor, r: $0.radius) } + extra
    var placed = existing
    let order = requests.sorted { ($0.must ? 0 : 1, -$0.priority, $0.id) < ($1.must ? 0 : 1, -$1.priority, $1.id) }
    for q in order {
      let (w, h) = (q.size.width, q.size.height)
      let right = CGRect(x: q.anchor.x + q.radius + gap, y: q.anchor.y - h / 2, width: w, height: h)
      let left = CGRect(x: q.anchor.x - q.radius - gap - w, y: q.anchor.y - h / 2, width: w, height: h)
      let below = CGRect(x: q.anchor.x - w / 2, y: q.anchor.y + q.radius + 2, width: w, height: h)
      let above = CGRect(x: q.anchor.x - w / 2, y: q.anchor.y - q.radius - 2 - h, width: w, height: h)
      // Then the four corners: a dot in a crowd often has room diagonally.
      let d = q.radius * 0.7 + gap
      let corners = [CGRect(x: q.anchor.x + d, y: q.anchor.y + d, width: w, height: h),
                     CGRect(x: q.anchor.x + d, y: q.anchor.y - d - h, width: w, height: h),
                     CGRect(x: q.anchor.x - d - w, y: q.anchor.y + d, width: w, height: h),
                     CGRect(x: q.anchor.x - d - w, y: q.anchor.y - d - h, width: w, height: h)]
      let candidates = q.sideOnly ? [q.left ? left : right]
        : q.below ? [below, above, right, left] + corners
        : (q.left ? [left, right, below, above] : [right, left, below, above]) + corners
      func free(_ r: CGRect) -> Bool {
        bounds.contains(r)
          && !placed.values.contains { $0.insetBy(dx: -2, dy: -1).intersects(r) }
          && !dots.contains { $0.id != q.id && circle($0.c, $0.r + 1, hits: r) }
      }
      if let r = candidates.first(where: free) {
        placed[q.id] = r
      } else if q.must {
        // A subject's label is shown whatever it covers, moved inside the view.
        var r = candidates.first { bounds.contains($0) } ?? candidates[0]
        r.origin.x = min(max(r.minX, bounds.minX), max(bounds.minX, bounds.maxX - r.width))
        r.origin.y = min(max(r.minY, bounds.minY), max(bounds.minY, bounds.maxY - r.height))
        placed[q.id] = r
      }
    }
    return placed
  }

  public static func circle(_ c: CGPoint, _ r: CGFloat, hits rect: CGRect) -> Bool {
    let nx = min(max(c.x, rect.minX), rect.maxX), ny = min(max(c.y, rect.minY), rect.maxY)
    return (c.x - nx) * (c.x - nx) + (c.y - ny) * (c.y - ny) < r * r
  }
}

// feature: graphs
/// The meetings' storylines on one time axis: every thread's row shares it, so the eye reads across rows what was
/// going on when. Days are UTC calendar days ("YYYY-MM-DD"); x runs 0...width, oldest on the left.
public enum GraphTimeline {
  /// The axis: from the window's first day (today − days) to today, widened to cover every meeting given.
  public static func range(days: Int, today: String, meetings: [String]) -> (start: String, end: String) {
    let end = max(today, meetings.max() ?? today)
    let startDay = PulseAnswer.day(end).map { iso($0.addingTimeInterval(-Double(max(1, days)) * 86_400)) } ?? end
    return (min(startDay, meetings.min() ?? startDay), end)
  }

  /// Where a day falls on the axis.
  public static func x(_ day: String, start: String, end: String, width: CGFloat) -> CGFloat {
    guard let s = PulseAnswer.day(start), let e = PulseAnswer.day(end), let d = PulseAnswer.day(day) else { return 0 }
    let span = max(86_400, e.timeIntervalSince(s))
    return CGFloat(max(0, min(1, d.timeIntervalSince(s) / span))) * width
  }

  /// Each meeting's x: by its day, and never closer than [spacing] to the one before (several on one day sit side by
  /// side), kept inside 0...width.
  public static func positions(_ meetings: [GraphThread.Meeting], start: String, end: String, width: CGFloat, spacing: CGFloat) -> [String: CGFloat] {
    let sorted = meetings.sorted { ($0.date, $0.time ?? "", $0.id) < ($1.date, $1.time ?? "", $1.id) }
    var xs = sorted.map { x($0.date, start: start, end: end, width: width) }
    for i in xs.indices.dropFirst() where xs[i] < xs[i - 1] + spacing { xs[i] = xs[i - 1] + spacing }
    // Pushed past the right end: pull back from the right, keeping the spacing.
    if let last = xs.indices.last, xs[last] > width {
      xs[last] = width
      for i in xs.indices.reversed().dropFirst() where xs[i] > xs[i + 1] - spacing { xs[i] = xs[i + 1] - spacing }
    }
    // Too many for the width: spread them evenly.
    if let first = xs.first, first < 0 {
      let step = sorted.count > 1 ? width / CGFloat(sorted.count - 1) : 0
      xs = sorted.indices.map { CGFloat($0) * step }
    }
    return Dictionary(uniqueKeysWithValues: zip(sorted.map(\.id), xs))
  }

  /// Which of the labels (centred under their x) fit without touching each other or leaving 0...width: the [first]
  /// ones (the newest, the picked) first, then left to right.
  public static func labels(_ items: [(id: String, x: CGFloat, width: CGFloat)], in width: CGFloat, gap: CGFloat = 6, first: [String] = []) -> [String: CGRect] {
    var placed: [String: CGRect] = [:]
    let order = items.sorted { (first.firstIndex(of: $0.id) ?? Int.max, $0.x) < (first.firstIndex(of: $1.id) ?? Int.max, $1.x) }
    for it in order {
      var r = CGRect(x: it.x - it.width / 2, y: 0, width: it.width, height: 1)
      r.origin.x = max(0, min(r.minX, width - it.width))
      guard r.minX >= 0, r.maxX <= width else { continue }
      if placed.values.contains(where: { $0.insetBy(dx: -gap / 2, dy: 0).intersects(r) }) { continue }
      placed[it.id] = r
    }
    return placed
  }

  /// The first of each month inside the axis, for the ticks.
  public static func months(start: String, end: String) -> [String] {
    guard let s = PulseAnswer.day(start), let e = PulseAnswer.day(end) else { return [] }
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
    var c = cal.dateComponents([.year, .month], from: s)
    c.day = 1; c.hour = 12
    var out: [String] = []
    while var d = cal.date(from: c), out.count < 40 {
      if d < s { c.month! += 1; continue }
      guard d <= e else { break }
      out.append(iso(d))
      c.month! += 1
      d = cal.date(from: c) ?? d
    }
    return out
  }

  public static func iso(_ d: Date) -> String {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
    let c = cal.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }
}
