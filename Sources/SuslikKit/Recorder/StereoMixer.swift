import Foundation

/// Lines up the two sides of a call into stereo frames: his microphone on the left, the other people (the call app's
/// sound) on the right, both mono at one rate. The sides arrive in buffers of their own sizes and times; frames go out
/// once both sides have them. A side that falls more than `maxLag` behind (a microphone that is off, a tap that
/// stalled, System Audio Recording not allowed) is filled with silence, so the other side is never held back for long.
public struct StereoMixer: Sendable {
  public enum Side: Sendable { case mine, theirs }
  public static let rate: Double = 48_000
  /// Frames one side may lead by before the other is filled with silence (one second).
  public let maxLag: Int
  private var mine: [Float] = []
  private var theirs: [Float] = []

  public init(maxLag: Int = Int(StereoMixer.rate)) { self.maxLag = maxLag }

  public mutating func add(_ side: Side, _ samples: [Float]) {
    switch side {
    case .mine: mine += samples
    case .theirs: theirs += samples
    }
  }

  /// The frames both sides have now, interleaved (left, right, left, right…).
  public mutating func take() -> [Float] {
    if mine.count - theirs.count > maxLag { theirs += [Float](repeating: 0, count: mine.count - theirs.count) }
    if theirs.count - mine.count > maxLag { mine += [Float](repeating: 0, count: theirs.count - mine.count) }
    return interleave(min(mine.count, theirs.count))
  }

  /// Everything left, the shorter side filled with silence (the end of the recording).
  public mutating func flush() -> [Float] {
    let n = max(mine.count, theirs.count)
    mine += [Float](repeating: 0, count: n - mine.count)
    theirs += [Float](repeating: 0, count: n - theirs.count)
    return interleave(n)
  }

  private mutating func interleave(_ n: Int) -> [Float] {
    guard n > 0 else { return [] }
    var out = [Float](repeating: 0, count: n * 2)
    for i in 0..<n { out[2 * i] = mine[i]; out[2 * i + 1] = theirs[i] }
    mine.removeFirst(n)
    theirs.removeFirst(n)
    return out
  }
}
