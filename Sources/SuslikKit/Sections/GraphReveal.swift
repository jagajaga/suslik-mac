import Foundation

// feature: graphs.circles.zoom
/// Semantic zoom of the circles (owner, 2026-11-19: "show lines, make it more interactive and if I zoom in show more
/// people"; the design notes §5 "How the apps draw it"; Android `sus/GraphReveal.java`). The server sends every
/// member of his circles with a reveal rank. The fitted picture shows the first [base] of them (each circle's two leads
/// among them); zooming in by z shows about base × z² people, so person number k (0-based, in reveal order) appears at
/// zoom √((k + 1) / base). Zooming out hides them again. Positions never depend on the zoom (GraphLayout lays everyone
/// out once, two people as far apart as the first zoom at which both show needs), so revealing never moves a dot.
///
/// Lines: a tie shows when both people do, and only each person's strongest few (more as he zooms in); bridges between
/// circles always, the picked person's all. Zoom here is relative to the fitted picture (1 = fitted).
public enum GraphReveal {
  /// The fitted picture shows about this many people, fewer in a small window (a Mac window is roomier than the phone
  /// the spec's 68 dp cell is for: one per 120 pt square, never more than 30 nor fewer than 12).
  public static let cell: CGFloat = 120
  public static let minBase = 12
  public static let maxBase = 30
  /// The layout spaces people for this many at the fitted zoom (the most a window shows): a smaller window shows fewer,
  /// later, so they are only further apart than the layout promised.
  public static let layoutBase = maxBase

  /// How many people the fitted picture shows in a drawing area of [size] points.
  public static func baseCount(_ size: CGSize) -> Int {
    let n = Int((max(0, size.width) * max(0, size.height) / (cell * cell)).rounded())
    return min(maxBase, max(minBase, n))
  }

  /// The zoom at which each person first shows: 1 for the first [base] in reveal order and for every lead, then
  /// √((k + 1) / base). An answer without ranks (an older server, the other views) shows everyone at 1.
  public static func revealScales(_ a: GraphAnswer, base: Int) -> [String: Double] {
    var at = Dictionary(uniqueKeysWithValues: a.nodes.map { ($0.id, 1.0) })
    guard a.ranked, base > 0 else { return at }
    let lead = Set(a.nodes.filter(\.meta.lead).map(\.id))
    for (k, id) in a.revealOrder.enumerated() {
      at[id] = lead.contains(id) ? 1 : max(1, ((Double(k) + 1) / Double(base)).squareRoot())
    }
    return at
  }

  /// Who shows at [zoom]: revealed by now, or [forced] (a focused circle's people, the picked one and its neighbours).
  public static func visible(_ revealAt: [String: Double], zoom: Double, forced: Set<String> = []) -> Set<String> {
    // A hair of slack: a zoom that stops at exactly someone's scale shows them.
    Set(revealAt.filter { $0.value <= zoom * 1.0001 }.keys).union(forced.filter { revealAt[$0] != nil })
  }

  // feature: graphs.circles.lines
  /// Lines each person keeps at [zoom]: 2 fitted, 3 once zoomed, 4 from 3× (all of them made a close-up a hairball).
  public static func linesPerPerson(_ zoom: Double) -> Int { zoom < 1.6 ? 2 : zoom < 3 ? 3 : 4 }

  /// Which ties are drawn: both ends visible, a strong tie, and among the [linesPerPerson] strongest of either end
  /// (strongest first; equal weights to the end revealed first). Bridges and every tie of [selected] always.
  public static func lines(_ a: GraphAnswer, visible: Set<String>, zoom: Double, selected: String? = nil) -> Set<String> {
    let pos = Dictionary(uniqueKeysWithValues: a.revealOrder.enumerated().map { ($1, $0) })
    let per = linesPerPerson(zoom)
    var out = Set<String>()
    var at: [String: [GraphEdge]] = [:]
    for e in a.edges where e.strong && visible.contains(e.source) && visible.contains(e.target) {
      if e.bridge || e.source == selected || e.target == selected { out.insert(e.id) }
      at[e.source, default: []].append(e)
      at[e.target, default: []].append(e)
    }
    for (me, es) in at {
      let sorted = es.sorted { x, y in
        if x.weight != y.weight { return x.weight > y.weight }
        let px = pos[x.other(me)] ?? Int.max, py = pos[y.other(me)] ?? Int.max
        return px != py ? px < py : x.id < y.id
      }
      for e in sorted.prefix(per) { out.insert(e.id) }
    }
    return out
  }
}
