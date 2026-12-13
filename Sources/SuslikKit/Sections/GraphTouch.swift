import Foundation

/// One finger on the iPhone's graph, told apart: a tap (down and up in place, quickly), a pan (it moved), a long press
/// (held in place). A pinch with a second finger cancels the tap and the long press, and the pan waits until the pinch
/// is over, then goes on from where the finger is (no jump). Pure: the canvas feeds it the touch's points and times.
public struct GraphTouch: Sendable, Equatable {
  public enum Event: Equatable, Sendable {
    case pan(CGSize)
    case tap(CGPoint)
    case longPress(CGPoint)
  }

  /// How far a finger may wander and still tap or hold (points).
  public static let slop: CGFloat = 8
  /// How long a hold takes to be a long press.
  public static let hold: TimeInterval = 0.45
  /// A press longer than this is no tap any more.
  public static let tapLimit: TimeInterval = 0.4

  public private(set) var start: CGPoint?
  public private(set) var startTime: Date?
  public private(set) var last: CGPoint?
  public private(set) var panning = false
  public private(set) var held = false
  public private(set) var pinched = false
  public private(set) var pinching = false

  public init() {}

  /// The finger is at [p] at [time] (the first call starts the touch). Returns a pan when it moved.
  public mutating func moved(to p: CGPoint, at time: Date) -> Event? {
    guard let s = start, let l = last else {
      start = p; startTime = time; last = p
      panning = false; held = false
      return nil
    }
    defer { last = p }
    if pinching { return nil }
    if !panning {
      guard !held, hypot(p.x - s.x, p.y - s.y) > Self.slop else { return nil }
      panning = true
      // The slop is not lost: the picture catches up with the finger.
      return .pan(CGSize(width: p.x - s.x, height: p.y - s.y))
    }
    return .pan(CGSize(width: p.x - l.x, height: p.y - l.y))
  }

  /// Time passes with the finger down: a hold in place becomes a long press, once.
  public mutating func tick(at time: Date) -> Event? {
    guard let s = start, let t = startTime, !panning, !held, !pinched, time.timeIntervalSince(t) >= Self.hold else { return nil }
    held = true
    return .longPress(s)
  }

  /// The finger lifts at [p]: a tap when it stayed in place, briefly, with no pinch and no long press.
  public mutating func ended(at p: CGPoint, at time: Date) -> Event? {
    defer { self = GraphTouch() }
    guard let s = start, let t = startTime, !panning, !held, !pinched else { return nil }
    guard hypot(p.x - s.x, p.y - s.y) <= Self.slop, time.timeIntervalSince(t) < Self.tapLimit else { return nil }
    return .tap(s)
  }

  /// A second finger: a pinch begins (no tap, no long press for this touch).
  public mutating func pinchBegan() { pinching = true; pinched = true; panning = start != nil }
  /// The pinch is over: a pan goes on from where the finger is now.
  public mutating func pinchEnded() { pinching = false }
}
