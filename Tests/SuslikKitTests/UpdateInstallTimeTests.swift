import Testing
@testable import SuslikKit

/// A downloaded update relaunches the app only when no one is using it.
@Suite struct UpdateInstallTimeTests {
  @Test func waitsForTheMacToBeLeftAlone() {
    #expect(!UpdateInstallTime.now(secondsSinceInput: 0, busy: false))
    #expect(!UpdateInstallTime.now(secondsSinceInput: UpdateInstallTime.idleSeconds - 1, busy: false))
    #expect(UpdateInstallTime.now(secondsSinceInput: UpdateInstallTime.idleSeconds, busy: false))
    #expect(UpdateInstallTime.now(secondsSinceInput: 8 * 3600, busy: false))
  }

  @Test func neverDuringALiveSession() {
    #expect(!UpdateInstallTime.now(secondsSinceInput: 8 * 3600, busy: true))
  }

  /// Soon enough that an update lands the same night, not so eager that a pause to read relaunches the app.
  @Test func theWaitIsMinutesNotSecondsOrHours() {
    #expect(UpdateInstallTime.idleSeconds >= 5 * 60 && UpdateInstallTime.idleSeconds <= 30 * 60)
    #expect(UpdateInstallTime.recheckSeconds <= UpdateInstallTime.idleSeconds / 5)
  }
}
