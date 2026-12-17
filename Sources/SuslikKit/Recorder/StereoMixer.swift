import Foundation

/// Lines up the two sides of a call into stereo frames: his microphone on the left, the other people (the call app's
/// sound) on the right, both mono at one rate. The sides arrive in buffers of their own sizes and times; frames go out
/// once both sides have them. A side that starts later than the other (the microphone starts after its permission and
/// its engine) begins with that much silence (`begin`), so the two line up in time; a side that falls behind afterwards by
/// more than its longest buffer and `maxLag` (a microphone that is off, a tap that stalled, System Audio Recording not
/// allowed, the two clocks drifting) is filled with silence, so the other side is never held back for long. Its longest
/// buffer counts because until a buffer ends nothing of it is here: a Bluetooth headset's microphone may hand over 0.4 s
/// at a time, and filling that gap each time would make the recording longer than the call.
public struct StereoMixer: Sendable {
  public enum Side: Sendable, Hashable { case mine, theirs }
  public static let rate: Double = 48_000
  /// Frames one side may lead by, over the other's longest buffer, before the other is filled with silence (a quarter
  /// of a second: little enough not to be heard as an echo of the conversation).
  public let maxLag: Int
  /// Frames kept back while the other side has not begun: its first buffer may end this much after it began, and only
  /// the silence before it may be written meanwhile.
  public let firstWait: Int
  /// The longest buffer each side gave (at most `firstWait`: a burst after a stall is no buffer size).
  private var longest: [Side: Int] = [:]
  private var mine: [Float] = []
  private var theirs: [Float] = []
  private var begun: Set<Side> = []
  /// Samples each side has had so far, silence included.
  private var had: [Side: Int] = [:]

  public init(maxLag: Int = Int(StereoMixer.rate / 4), firstWait: Int = Int(StereoMixer.rate)) {
    self.maxLag = maxLag
    self.firstWait = firstWait
  }

  /// A side's first samples, `late` seconds after the recording started (its first buffer's end, less its own length):
  /// that side begins with that much silence, less what `take` already filled it with while it had not begun. Once
  /// per side.
  public mutating func begin(_ side: Side, late: Double) {
    guard !begun.contains(side) else { return }
    begun.insert(side)
    append(side, [Float](repeating: 0, count: max(0, Int(late * Self.rate) - had[side, default: 0])))
  }

  public func hasBegun(_ side: Side) -> Bool { begun.contains(side) }

  public mutating func add(_ side: Side, _ samples: [Float]) {
    longest[side] = max(longest[side, default: 0], min(samples.count, firstWait))
    append(side, samples)
  }

  private mutating func append(_ side: Side, _ samples: [Float]) {
    had[side, default: 0] += samples.count
    switch side {
    case .mine: mine += samples
    case .theirs: theirs += samples
    }
  }

  /// The frames both sides have now, interleaved (left, right, left, right…).
  public mutating func take() -> [Float] {
    fill(.theirs, behind: mine.count - theirs.count)
    fill(.mine, behind: theirs.count - mine.count)
    return interleave(min(mine.count, theirs.count))
  }

  /// Silence for a side too far behind, up to where its next buffer may begin.
  private mutating func fill(_ side: Side, behind: Int) {
    let room = begun.contains(side) ? longest[side, default: 0] : firstWait
    guard behind > room + (begun.contains(side) ? maxLag : 0) else { return }
    append(side, [Float](repeating: 0, count: behind - room))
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
