import Foundation
import Testing

// Waiting in tests: for a condition, never for the clock. One file for both test targets (Tests/SuslikTests/Support/
// Eventually.swift is a link to this one).
//
// CI runs the tests on the Mac builder next to other builds; a test that gave a condition 1 s, or slept 200 ms and then looked,
// failed whenever the Mac was busy (a different test each run). `until` returns the moment the condition holds, so its
// long deadline costs a passing run nothing: it only says how long a real failure takes to be reported.

/// How long `until` waits for a condition by default: long enough for a loaded Mac, short enough that a broken test
/// still ends. SUSLIK_TEST_WAIT (seconds) sets another. 60 s was not enough once the builder was swapping (run
/// 49068060482): 300 rows laid out off the main thread, a drop's file copied, a 0.05 s timer on the global queue each
/// came after more than a minute, and those tests ran 90 to 170 s. A passing run never waits this long.
let waitLimit: Duration = .seconds(ProcessInfo.processInfo.environment["SUSLIK_TEST_WAIT"].flatMap(Double.init) ?? 180)

/// Waits until `ok` holds, looking every 10 ms, for at most `timeout`. On the caller's actor (the main actor for most
/// suites), so `ok` may read its state; the actor is free between looks. Gives up with an issue naming `what` (and the
/// line it waited on). Returns whether `ok` held.
@discardableResult
func until(_ what: @autoclosure () -> String = "the condition", timeout: Duration = waitLimit,
           isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation,
           _ ok: () async throws -> Bool) async rethrows -> Bool {
  let clock = ContinuousClock()
  let end = clock.now.advanced(by: timeout)
  while true {
    if try await ok() { return true }
    if clock.now >= end || Task.isCancelled { break }
    try? await Task.sleep(for: .milliseconds(10))
  }
  Issue.record("Waited \(timeout) for \(what()); it never happened", sourceLocation: sourceLocation)
  return false
}

/// `until`, for a test that cannot go on without the condition: throws (after the issue) when it never holds.
func untilOrStop(_ what: @autoclosure () -> String = "the condition", timeout: Duration = waitLimit,
                 isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation,
                 _ ok: () async throws -> Bool) async throws {
  if try await !until(what(), timeout: timeout, sourceLocation: sourceLocation, ok) { throw WaitedTooLong(what: what()) }
}

struct WaitedTooLong: Error, CustomStringConvertible {
  let what: String
  var description: String { "waited too long for \(what)" }
}

/// For "this must not happen": waits `window` and records an issue if `happened` became true in it. A slow Mac can
/// only make it pass (the thing had less of a chance), never fail. Returns early with the issue once it happened.
func never(_ what: @autoclosure () -> String, within window: Duration, isolation: isolated (any Actor)? = #isolation,
           sourceLocation: SourceLocation = #_sourceLocation, _ happened: () async throws -> Bool) async rethrows {
  let clock = ContinuousClock()
  let end = clock.now.advanced(by: window)
  repeat {
    if try await happened() { Issue.record("\(what()) happened", sourceLocation: sourceLocation); return }
    try? await Task.sleep(for: .milliseconds(10))
  } while clock.now < end && !Task.isCancelled
  if try await happened() { Issue.record("\(what()) happened", sourceLocation: sourceLocation) }
}
